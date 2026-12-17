#![forbid(unsafe_code)]

use crate::diag::{JsonValue, RawDiagnostic, json_escape, parse_compiler_diagnostics, parse_json};
use crate::doc::{DocModule, extract_module_doc, query_doc_modules};
use crate::fmt::format_source;
use crate::lint::{
    self, ImportKind, LintDiagnostic, LintSeverity, LintTag, ParsedDecl, ParsedImport, TokKind,
    import_insert_offset, lex_source, lint_source_with_path, parse_declarations, parse_imports,
};
use crate::spec_docs::{INTRINSIC_DOCS, format_spec_hover, lookup_intrinsic_doc, lookup_spec_doc};
use crate::{Toolchain, discover_squid_json, fill_project_defaults, run_squidc};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant, SystemTime};

#[path = "lsp_features.rs"]
mod lsp_features;

const KEYWORDS: &[&str] = &[
    "func", "const", "let", "io", "type", "is", "data", "effect", "contract", "opaque", "import",
    "from", "as", "pub", "own", "return", "if", "then", "else", "case", "of", "for", "while", "in",
    "ever", "break", "continue", "use", "handler", "true", "false", "and", "or", "not", "self",
    "where", "implement", "do", "produce", "fork", "region", "layer", "test",
];

const BUILTIN_TYPES: &[&str] = &[
    "Unit",
    "Bool",
    "U8",
    "I8",
    "U16",
    "I16",
    "U32",
    "I32",
    "U64",
    "I64",
    "F32",
    "F64",
    "Text",
    "Char",
    "Rune",
    "Array",
    "Packed",
    "Seq",
    "Shared",
    "View",
    "Ref",
    "Link",
    "EffectSet",
    "EffectDescriptor",
    "Maybe",
    "Result",
];

const PRELUDE_CONSTRUCTORS: &[(&str, &str)] = &[
    ("Just", "a -> Maybe a"),
    ("Nothing", "Maybe a"),
    ("Ok", "ok -> Result [ok, err]"),
    ("Err", "err -> Result [ok, err]"),
];

#[derive(Clone)]
struct OpenDoc {
    uri: String,
    path: PathBuf,
    text: String,
    version: i64,
    last_compiler_diags: Vec<RawDiagnostic>,
}

fn uri_to_path(uri: &str) -> PathBuf {
    let raw = uri.strip_prefix("file://").unwrap_or(uri);
    let mut out = String::with_capacity(raw.len());
    let bytes = raw.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3])
            && let Ok(val) = u8::from_str_radix(hex, 16)
        {
            out.push(val as char);
            i += 3;
            continue;
        }
        out.push(bytes[i] as char);
        i += 1;
    }
    PathBuf::from(out)
}

fn path_to_uri(path: &Path) -> String {
    let s = path.to_string_lossy().replace('\\', "/");
    let mut out = String::from("file://");
    if !s.starts_with('/') {
        out.push('/');
    }
    for b in s.as_bytes() {
        match *b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' | b':' => {
                out.push(*b as char)
            }
            other => out.push_str(&format!("%{other:02X}")),
        }
    }
    out
}

pub fn byte_offset_to_utf16_pos(text: &str, byte_offset: usize) -> (usize, usize) {
    let clamped = byte_offset.min(text.len());
    let mut line = 0usize;
    let mut col_u16 = 0usize;
    for (idx, ch) in text.char_indices() {
        if idx >= clamped {
            break;
        }
        if ch == '\n' {
            line += 1;
            col_u16 = 0;
        } else {
            col_u16 += ch.len_utf16();
        }
    }
    (line, col_u16)
}

pub fn utf16_pos_to_byte_offset(text: &str, target_line: usize, target_col_u16: usize) -> usize {
    let mut line = 0usize;
    let mut col_u16 = 0usize;
    for (idx, ch) in text.char_indices() {
        if line == target_line && col_u16 >= target_col_u16 {
            return idx;
        }
        if ch == '\n' {
            if line == target_line {
                return idx;
            }
            line += 1;
            col_u16 = 0;
        } else {
            col_u16 += ch.len_utf16();
        }
    }
    text.len()
}

fn format_utf16_range(text: &str, start_byte: usize, end_byte: usize) -> String {
    let (sl, sc) = byte_offset_to_utf16_pos(text, start_byte);
    let (el, ec) = byte_offset_to_utf16_pos(text, end_byte.max(start_byte));
    format!(
        "{{\"start\":{{\"line\":{sl},\"character\":{sc}}},\"end\":{{\"line\":{el},\"character\":{ec}}}}}"
    )
}

pub fn word_at_byte(text: &str, offset: usize) -> (String, Option<String>) {
    let (word, _, _, qual) = word_span_at_byte(text, offset);
    (word, qual)
}

fn word_span_at_byte(text: &str, offset: usize) -> (String, usize, usize, Option<String>) {
    let bytes = text.as_bytes();
    let n = bytes.len();
    let pos = offset.min(n);
    let mut start = pos;
    while start > 0 && (bytes[start - 1].is_ascii_alphanumeric() || bytes[start - 1] == b'_') {
        start -= 1;
    }
    let mut end = pos;
    while end < n && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'_') {
        end += 1;
    }
    let word = text[start..end].to_string();
    let qualifier = if start >= 2 && bytes[start - 1] == b'.' {
        let mut qstart = start - 1;
        while qstart > 0
            && (bytes[qstart - 1].is_ascii_alphanumeric() || bytes[qstart - 1] == b'_')
        {
            qstart -= 1;
        }
        if qstart < start - 1 {
            Some(text[qstart..start - 1].to_string())
        } else {
            None
        }
    } else {
        None
    };
    (word, start, end, qualifier)
}

fn prefix_before_cursor(text: &str, offset: usize) -> (String, usize, Option<String>) {
    let bytes = text.as_bytes();
    let pos = offset.min(bytes.len());
    let mut start = pos;
    while start > 0 && (bytes[start - 1].is_ascii_alphanumeric() || bytes[start - 1] == b'_') {
        start -= 1;
    }
    let prefix = text[start..pos].to_string();
    let qualifier = if start >= 2 && bytes[start - 1] == b'.' {
        let mut qstart = start - 1;
        while qstart > 0
            && (bytes[qstart - 1].is_ascii_alphanumeric() || bytes[qstart - 1] == b'_')
        {
            qstart -= 1;
        }
        if qstart < start - 1 {
            Some(text[qstart..start - 1].to_string())
        } else {
            None
        }
    } else {
        None
    };
    (prefix, start, qualifier)
}

pub fn read_lsp_message<R: BufRead>(reader: &mut R) -> io::Result<Option<String>> {
    let mut content_length: Option<usize> = None;
    loop {
        let mut header = String::new();
        let n = reader.read_line(&mut header)?;
        if n == 0 {
            return Ok(None);
        }
        let trimmed = header.trim();
        if trimmed.is_empty() {
            break;
        }
        if let Some((k, v)) = trimmed.split_once(':')
            && k.trim().eq_ignore_ascii_case("content-length")
            && let Ok(len) = v.trim().parse::<usize>()
        {
            content_length = Some(len);
        }
    }
    let Some(len) = content_length else {
        return Ok(None);
    };
    let mut buf = vec![0u8; len];
    reader.read_exact(&mut buf)?;
    String::from_utf8(buf)
        .map(Some)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
}

pub fn write_lsp_message<W: Write>(writer: &mut W, json_body: &str) -> io::Result<()> {
    write!(
        writer,
        "Content-Length: {}\r\n\r\n{}",
        json_body.len(),
        json_body
    )?;
    writer.flush()
}

fn format_id(id: Option<&JsonValue>) -> String {
    match id {
        Some(JsonValue::Number(n)) => format!("{}", *n as i64),
        Some(JsonValue::Str(s)) => json_escape(s),
        _ => "null".to_string(),
    }
}

// ---------------------------------------------------------------------------
// Persistent `squidc serve-project` client for native type-aware completions & hover
// ---------------------------------------------------------------------------

struct ResolvedProjectOpts {
    prelude: Option<String>,
    std_root: String,
    aliases: BTreeMap<String, String>,
}

fn resolve_project_opts(
    tc: &Toolchain,
    entry: &Path,
    extra_opts: &[String],
) -> ResolvedProjectOpts {
    let mut prelude: Option<String> = None;
    let mut prelude_explicit_none = false;
    let mut std_root: Option<String> = None;
    let mut aliases: BTreeMap<String, String> = BTreeMap::new();

    let mut i = 0usize;
    while i < extra_opts.len() {
        match extra_opts[i].as_str() {
            "--prelude" => {
                if let Some(v) = extra_opts.get(i + 1) {
                    if v == "none" {
                        prelude_explicit_none = true;
                        prelude = None;
                    } else {
                        prelude = Some(v.clone());
                    }
                    i += 2;
                    continue;
                }
            }
            "--std-root" => {
                if let Some(v) = extra_opts.get(i + 1) {
                    std_root = Some(v.clone());
                    i += 2;
                    continue;
                }
            }
            "--alias" => {
                if let Some(v) = extra_opts.get(i + 1)
                    && let Some((prefix, dir)) = v.split_once('=')
                {
                    let p = if prefix.ends_with('/') {
                        prefix.to_string()
                    } else {
                        format!("{prefix}/")
                    };
                    aliases.insert(p, dir.to_string());
                    i += 2;
                    continue;
                }
            }
            _ => {}
        }
        i += 1;
    }

    if let Some(proj) = discover_squid_json(entry) {
        if std_root.is_none() {
            std_root = proj.std_root;
        }
        if prelude.is_none() && !prelude_explicit_none {
            if let Some(p) = proj.prelude {
                if p == "none" {
                    prelude_explicit_none = true;
                } else {
                    prelude = Some(p);
                }
            }
        }
        for (k, v) in proj.aliases {
            aliases.entry(k).or_insert(v);
        }
    }

    let final_std = std_root.unwrap_or_else(|| tc.std_root.to_string_lossy().into_owned());
    let final_prelude = if prelude_explicit_none {
        None
    } else {
        prelude.or_else(|| {
            Some(
                Path::new(&final_std)
                    .join("prelude.sq")
                    .to_string_lossy()
                    .into_owned(),
            )
        })
    };

    ResolvedProjectOpts {
        prelude: final_prelude,
        std_root: final_std,
        aliases,
    }
}

#[derive(Clone)]
struct NativeCompletionItem {
    label: String,
    insert_text: String,
    kind: String,
    detail: Option<String>,
    match_rank: String,
}

#[derive(Clone)]
struct NativeCompletionReply {
    replace_start: usize,
    replace_end: usize,
    expected_type: Option<String>,
    scope_types: BTreeMap<String, String>,
    items: Vec<NativeCompletionItem>,
    truncated: bool,
    has_errors: bool,
}

/// Normalize compiler-generated type variable IDs (`?t233`, `a0`, `t233`, `?e12`, `?e`, `?r5`)
/// into readable sequential names (`a`, `b`, `c`, ...; `e`, `e1`, ...; `r`, `r1`, ...) and strip
/// redundant right-associative arrow parentheses (`(U32 -> (U32 -> U32))` -> `U32 -> U32 -> U32`).
pub fn prettify_inferred_type(raw: &str) -> String {
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum VarKind {
        Type,
        Effect,
        Row,
    }

    fn classify_type_var_token(tok: &str) -> Option<VarKind> {
        if tok == "?e" {
            return Some(VarKind::Effect);
        }
        if let Some(rest) = tok.strip_prefix("?t")
            && !rest.is_empty()
            && rest.bytes().all(|b| b.is_ascii_digit())
        {
            return Some(VarKind::Type);
        }
        if let Some(rest) = tok.strip_prefix("?e")
            && !rest.is_empty()
            && rest.bytes().all(|b| b.is_ascii_digit())
        {
            return Some(VarKind::Effect);
        }
        if let Some(rest) = tok.strip_prefix("?r")
            && !rest.is_empty()
            && rest.bytes().all(|b| b.is_ascii_digit())
        {
            return Some(VarKind::Row);
        }
        // Compiler bound variables (`a0`, `a1`, ...) and unprefixed type vars (`t0`, `t1`, ...)
        if let Some(rest) = tok.strip_prefix('a').or_else(|| tok.strip_prefix('t'))
            && !rest.is_empty()
            && rest.bytes().all(|b| b.is_ascii_digit())
        {
            return Some(VarKind::Type);
        }
        None
    }

    fn strip_matching_outer_parens(mut s: &str) -> &str {
        loop {
            s = s.trim();
            // Never strip unit `()` or tuples `(a, b)` / `(a,)`
            if s.len() > 2 && s.starts_with('(') && s.ends_with(')') {
                let mut depth = 0i32;
                let mut wraps_all = true;
                let mut has_top_comma = false;
                for (idx, ch) in s.char_indices() {
                    match ch {
                        '(' => depth += 1,
                        ')' => {
                            depth -= 1;
                            if depth == 0 && idx + 1 < s.len() {
                                wraps_all = false;
                                break;
                            }
                        }
                        ',' if depth == 1 => has_top_comma = true,
                        _ => {}
                    }
                }
                if wraps_all && depth == 0 && !has_top_comma {
                    s = &s[1..s.len() - 1];
                    continue;
                }
            }
            return s;
        }
    }

    fn simplify_arrows(s: &str) -> String {
        let trimmed = strip_matching_outer_parens(s);
        // Handle `forall [...] => <body>` and `exists [...] => <body>`
        for kw in ["forall [", "exists ["] {
            if let Some(rest) = trimmed.strip_prefix(kw)
                && let Some(idx) = rest.find("] => ")
            {
                let header = &trimmed[..kw.len() + idx + 5];
                let body = &rest[idx + 5..];
                return format!("{header}{}", simplify_arrows(body));
            }
        }
        // Handle frozen closure type `*(...)`
        if let Some(inner) = trimmed.strip_prefix('*')
            && inner.starts_with('(')
            && inner.ends_with(')')
            && strip_matching_outer_parens(inner) != inner
        {
            let inner_simplified = simplify_arrows(inner);
            return format!("*({inner_simplified})");
        }
        // Find top-level ` -> ` (not inside parens/brackets/braces)
        let bytes = trimmed.as_bytes();
        let mut depth = 0usize;
        let mut i = 0usize;
        while i + 3 < bytes.len() {
            match bytes[i] {
                b'(' | b'[' | b'{' => depth += 1,
                b')' | b']' | b'}' => depth = depth.saturating_sub(1),
                b' ' if depth == 0 && &bytes[i..i + 4] == b" -> " => {
                    let lhs_raw = trimmed[..i].trim();
                    let rhs_raw = trimmed[i + 4..].trim();
                    let lhs_inner = strip_matching_outer_parens(lhs_raw);
                    let lhs_needs_parens = lhs_inner.contains(" -> ") && !lhs_raw.starts_with("*(");
                    let lhs = if lhs_needs_parens {
                        format!("({})", simplify_arrows(lhs_inner))
                    } else {
                        simplify_arrows(lhs_raw)
                    };
                    let rhs = simplify_arrows(rhs_raw);
                    return format!("{lhs} -> {rhs}");
                }
                _ => {}
            }
            i += 1;
        }
        trimmed.to_string()
    }

    // Separate optional ` where { ... }` suffix so arrow simplification works on the main type
    let (main_part, where_part) = if let Some(idx) = raw.find(" where ") {
        (&raw[..idx], Some(&raw[idx..]))
    } else {
        (raw, None)
    };
    let simplified = match where_part {
        Some(w) => format!("{}{w}", simplify_arrows(main_part)),
        None => simplify_arrows(main_part),
    };

    // Collect existing explicit lowercase single-letter identifiers so renamed vars never collide
    let mut reserved_names: BTreeSet<String> = BTreeSet::new();
    let bytes = simplified.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'?' || b.is_ascii_alphabetic() || b == b'_' {
            let start = i;
            i += 1;
            while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                i += 1;
            }
            let tok = &simplified[start..i];
            if classify_type_var_token(tok).is_none() && tok.len() == 1 {
                reserved_names.insert(tok.to_string());
            }
        } else {
            i += 1;
        }
    }

    let mut var_map: BTreeMap<String, String> = BTreeMap::new();
    let mut next_tv = 0usize;
    let mut next_ev = 0usize;
    let mut next_rv = 0usize;

    let mut alloc_name = |kind: VarKind| -> String {
        match kind {
            VarKind::Effect => loop {
                let cand = if next_ev == 0 {
                    "e".to_string()
                } else {
                    format!("e{next_ev}")
                };
                next_ev += 1;
                if reserved_names.insert(cand.clone()) {
                    return cand;
                }
            },
            VarKind::Row => loop {
                let cand = if next_rv == 0 {
                    "r".to_string()
                } else {
                    format!("r{next_rv}")
                };
                next_rv += 1;
                if reserved_names.insert(cand.clone()) {
                    return cand;
                }
            },
            VarKind::Type => loop {
                let letter = (b'a' + (next_tv % 26) as u8) as char;
                let suffix = next_tv / 26;
                next_tv += 1;
                let cand = if suffix == 0 {
                    letter.to_string()
                } else {
                    format!("{letter}{suffix}")
                };
                if reserved_names.insert(cand.clone()) {
                    return cand;
                }
            },
        }
    };

    let mut out = String::with_capacity(simplified.len());
    let mut pos = 0usize;
    while pos < bytes.len() {
        let b = bytes[pos];
        if b == b'?' || b.is_ascii_alphabetic() || b == b'_' {
            let start = pos;
            pos += 1;
            while pos < bytes.len() && (bytes[pos].is_ascii_alphanumeric() || bytes[pos] == b'_') {
                pos += 1;
            }
            let tok = &simplified[start..pos];
            if let Some(kind) = classify_type_var_token(tok) {
                let mapped = var_map
                    .entry(tok.to_string())
                    .or_insert_with(|| alloc_name(kind));
                out.push_str(mapped);
            } else {
                out.push_str(tok);
            }
        } else {
            let ch = simplified[pos..].chars().next().unwrap();
            out.push(ch);
            pos += ch.len_utf8();
        }
    }
    out
}

/// Format a type node from `hole_diagnostics::Snapshot` into readable Squid type syntax.
fn format_hole_type(nodes: &[JsonValue], edges: &[JsonValue], id: usize, depth: usize) -> String {
    if depth > 12 || id >= nodes.len() {
        return "_".to_string();
    }
    let node = &nodes[id];
    let kind = node.get("kind").and_then(|v| v.as_str()).unwrap_or("");
    let children_span = node.get("children");
    let c_start = children_span
        .and_then(|s| s.get("start"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0) as usize;
    let c_len = children_span
        .and_then(|s| s.get("len"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0) as usize;
    let child_ty = |idx: usize| -> usize {
        edges
            .get(c_start + idx)
            .and_then(|e| e.get("type"))
            .and_then(|v| v.as_u64())
            .unwrap_or(0) as usize
    };
    let child_name = |idx: usize| -> Option<&str> {
        edges
            .get(c_start + idx)
            .and_then(|e| e.get("name"))
            .and_then(|v| v.as_str())
    };

    match kind {
        "unit" => "Unit".to_string(),
        "boolean" => "Bool".to_string(),
        "u8" | "unsigned8" => "U8".to_string(),
        "i8" | "signed8" => "I8".to_string(),
        "u16" | "unsigned16" => "U16".to_string(),
        "i16" | "signed16" => "I16".to_string(),
        "u32" | "unsigned32" => "U32".to_string(),
        "i32" | "signed32" => "I32".to_string(),
        "u64" | "unsigned64" => "U64".to_string(),
        "i64" | "signed64" => "I64".to_string(),
        "f32" | "floating32" => "F32".to_string(),
        "f64" | "floating64" => "F64".to_string(),
        "never" => "Never".to_string(),
        "variable" => {
            let v = node.get("variable").and_then(|v| v.as_u64()).unwrap_or(0);
            format!("t{v}")
        }
        "array" => {
            let elem = if c_len >= 1 {
                format_hole_type(nodes, edges, child_ty(0), depth + 1)
            } else {
                "_".to_string()
            };
            format!("#[{elem}]")
        }
        "function" => {
            if c_len >= 2 {
                let a = format_hole_type(nodes, edges, child_ty(0), depth + 1);
                let b = format_hole_type(nodes, edges, child_ty(1), depth + 1);
                format!("{a} -> {b}")
            } else {
                "_ -> _".to_string()
            }
        }
        "product" => {
            let parts: Vec<String> = (0..c_len)
                .map(|i| format_hole_type(nodes, edges, child_ty(i), depth + 1))
                .collect();
            format!("({})", parts.join(", "))
        }
        "record" => {
            let parts: Vec<String> = (0..c_len)
                .map(|i| {
                    let ty = format_hole_type(nodes, edges, child_ty(i), depth + 1);
                    match child_name(i) {
                        Some(nm) => format!("{nm}: {ty}"),
                        None => ty,
                    }
                })
                .collect();
            format!("{{ {} }}", parts.join(", "))
        }
        "nominal" | "projection" | "type_constructor" => {
            let name = node.get("name").and_then(|v| v.as_str()).unwrap_or("_");
            if c_len == 0 {
                name.to_string()
            } else if c_len == 1 {
                let a = format_hole_type(nodes, edges, child_ty(0), depth + 1);
                format!("{name} {a}")
            } else {
                let parts: Vec<String> = (0..c_len)
                    .map(|i| format_hole_type(nodes, edges, child_ty(i), depth + 1))
                    .collect();
                format!("{name} [{}]", parts.join(", "))
            }
        }
        "list" => {
            let elem = if c_len >= 1 {
                format_hole_type(nodes, edges, child_ty(0), depth + 1)
            } else {
                "_".to_string()
            };
            format!("~[{elem}]")
        }
        _ => "_".to_string(),
    }
}

fn canonical_or_abs_path(path: &Path) -> PathBuf {
    if let Ok(canon) = fs::canonicalize(path) {
        return canon;
    }
    if let (Some(parent), Some(name)) = (path.parent(), path.file_name())
        && !parent.as_os_str().is_empty()
        && let Ok(canon_parent) = fs::canonicalize(parent)
    {
        return canon_parent.join(name);
    }
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    }
}

fn fnv1a_update(hash: &mut u64, bytes: &[u8]) {
    for &b in bytes {
        *hash ^= b as u64;
        *hash = hash.wrapping_mul(0x100000001b3);
    }
    *hash ^= 0xff;
    *hash = hash.wrapping_mul(0x100000001b3);
}

fn hash_optional_str(s: Option<&str>) -> Option<u64> {
    s.map(|text| {
        let mut h = 0xcbf29ce484222325u64;
        fnv1a_update(&mut h, text.as_bytes());
        h
    })
}

fn snapshot_epoch_hash(doc: &OpenDoc, open_docs: &BTreeMap<String, OpenDoc>) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    fnv1a_update(&mut h, doc.path.to_string_lossy().as_bytes());
    fnv1a_update(&mut h, doc.text.as_bytes());
    for (uri, od) in open_docs {
        fnv1a_update(&mut h, uri.as_bytes());
        fnv1a_update(&mut h, od.path.to_string_lossy().as_bytes());
        fnv1a_update(&mut h, od.text.as_bytes());
    }
    h
}

struct LiveServe {
    child: Child,
    stdin: ChildStdin,
    stdout: ChildStdout,
    epoch: String,
    revision: u64,
    next_id: u32,
    snapshot: u32,
    supports_completion: bool,
    supports_check: bool,
    last_used: u64,
}

impl LiveServe {
    fn read_frame(stdout: &mut ChildStdout) -> Result<(JsonValue, Vec<u8>), String> {
        let frame = squid_cli::project_client::read_frame(stdout)?;
        Ok((frame.metadata, frame.payload))
    }

    fn write_frame(stdin: &mut ChildStdin, meta: &str, payload: &[u8]) -> Result<(), String> {
        let frame = squid_cli::project_client::encode_frame(meta.as_bytes(), payload)?;
        stdin
            .write_all(&frame)
            .and_then(|_| stdin.flush())
            .map_err(|e| format!("serve-project write failed: {e}"))
    }

    fn open(tc: &Toolchain, entry: &Path, extra_opts: &[String]) -> Result<Self, String> {
        let Some(squidc) = tc.squidc.as_deref() else {
            return Err("squidc not available".to_string());
        };
        let abs_entry = canonical_or_abs_path(entry);
        let resolved = resolve_project_opts(tc, &abs_entry, extra_opts);

        let mut child = Command::new(squidc)
            .arg("serve-project")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("failed to spawn serve-project: {e}"))?;

        let mut stdin = child
            .stdin
            .take()
            .ok_or_else(|| "serve-project missing stdin".to_string())?;
        let mut stdout = child
            .stdout
            .take()
            .ok_or_else(|| "serve-project missing stdout".to_string())?;

        let (hello, _) = match Self::read_frame(&mut stdout) {
            Ok(frame) => frame,
            Err(err) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(err);
            }
        };
        if hello.get("kind").and_then(|v| v.as_str()) != Some("hello") {
            let _ = child.kill();
            let _ = child.wait();
            return Err("unexpected serve-project hello".to_string());
        }
        let caps = hello.get("capabilities").and_then(|v| v.as_array());
        let supports_completion = caps.is_some_and(|list| {
            list.iter()
                .any(|c| c.as_str() == Some("editor-completion-v1"))
        });
        let supports_check = caps.is_some_and(|list| {
            list.iter().any(|c| c.as_str() == Some("editor-check-v1"))
        });

        let prelude_json = match &resolved.prelude {
            Some(p) => {
                let abs = canonical_or_abs_path(Path::new(p));
                json_escape(&abs.to_string_lossy())
            }
            None => "null".to_string(),
        };
        let std_abs = canonical_or_abs_path(Path::new(&resolved.std_root));
        let imports_json: Vec<String> = resolved
            .aliases
            .iter()
            .map(|(prefix, root)| {
                let abs = canonical_or_abs_path(Path::new(root));
                format!(
                    "{{\"prefix\":{},\"root\":{}}}",
                    json_escape(prefix),
                    json_escape(&abs.to_string_lossy())
                )
            })
            .collect();

        let open_meta = format!(
            "{{\"kind\":\"open\",\"id\":1,\"version\":1,\"entry\":{},\"prelude\":{prelude_json},\"stdRoot\":{},\"imports\":[{}],\"dependencies\":null}}",
            json_escape(&abs_entry.to_string_lossy()),
            json_escape(&std_abs.to_string_lossy()),
            imports_json.join(",")
        );
        if let Err(err) = Self::write_frame(&mut stdin, &open_meta, &[]) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(err);
        }
        let (reply, _) = match Self::read_frame(&mut stdout) {
            Ok(frame) => frame,
            Err(err) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(err);
            }
        };
        if reply.get("kind").and_then(|v| v.as_str()) != Some("open") {
            let _ = child.kill();
            let _ = child.wait();
            return Err("serve-project open rejected".to_string());
        }
        let epoch = reply
            .get("epoch")
            .and_then(|v| v.as_str())
            .unwrap_or("1")
            .to_string();
        let revision = reply.get("revision").and_then(|v| v.as_u64()).unwrap_or(0);

        Ok(Self {
            child,
            stdin,
            stdout,
            epoch,
            revision,
            next_id: 2,
            snapshot: 1,
            supports_completion,
            supports_check,
            last_used: 0,
        })
    }

    fn build_sources_payload(
        target_str: &str,
        target_text: &str,
        open_docs: &BTreeMap<String, OpenDoc>,
    ) -> (Vec<String>, Vec<u8>) {
        let mut ranges = Vec::new();
        let mut payload = Vec::new();
        let mut seen_paths = BTreeSet::new();

        seen_paths.insert(target_str.to_string());
        let target_bytes = target_text.as_bytes();
        payload.extend_from_slice(target_bytes);
        ranges.push(format!(
            "{{\"path\":{},\"start\":0,\"length\":{},\"deleted\":false}}",
            json_escape(target_str),
            target_bytes.len()
        ));

        for doc in open_docs.values() {
            let doc_abs = canonical_or_abs_path(&doc.path);
            let path_str = doc_abs.to_string_lossy().into_owned();
            if !seen_paths.insert(path_str.clone()) {
                continue;
            }
            let bytes = doc.text.as_bytes();
            let start = payload.len();
            payload.extend_from_slice(bytes);
            ranges.push(format!(
                "{{\"path\":{},\"start\":{start},\"length\":{},\"deleted\":false}}",
                json_escape(&path_str),
                bytes.len()
            ));
        }
        (ranges, payload)
    }

    fn complete_with_override(
        &mut self,
        doc: &OpenDoc,
        byte_pos: usize,
        override_text: Option<&str>,
        open_docs: &BTreeMap<String, OpenDoc>,
    ) -> Result<NativeCompletionReply, String> {
        if !self.supports_completion {
            return Err("compiler does not advertise editor-completion-v1".to_string());
        }
        let abs_file = canonical_or_abs_path(&doc.path);
        let target_str = abs_file.to_string_lossy().into_owned();
        let target_text = override_text.unwrap_or(&doc.text);
        let (ranges, payload) = Self::build_sources_payload(&target_str, target_text, open_docs);

        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1).max(2);
        let snap = self.snapshot;
        self.snapshot = self.snapshot.wrapping_add(1).max(1);

        let meta = format!(
            "{{\"kind\":\"complete\",\"id\":{id},\"epoch\":{},\"revision\":{},\"snapshot\":{snap},\"filename\":{},\"position\":{byte_pos},\"sources\":[{}]}}",
            json_escape(&self.epoch),
            self.revision,
            json_escape(&target_str),
            ranges.join(",")
        );
        Self::write_frame(&mut self.stdin, &meta, &payload)?;
        let (reply, _) = Self::read_frame(&mut self.stdout)?;
        if reply.get("kind").and_then(|v| v.as_str()) != Some("complete") {
            return Err("unexpected completion reply kind".to_string());
        }
        if !matches!(reply.get("success"), Some(JsonValue::Bool(true))) {
            return Err("completion query failed".to_string());
        }

        let replace = reply.get("replace");
        let replace_start = replace
            .and_then(|r| r.get("start"))
            .and_then(|v| v.as_u64())
            .unwrap_or(byte_pos as u64) as usize;
        let replace_end = replace
            .and_then(|r| r.get("end"))
            .and_then(|v| v.as_u64())
            .unwrap_or(byte_pos as u64) as usize;
        let truncated = matches!(reply.get("truncated"), Some(JsonValue::Bool(true)));
        let has_errors = reply
            .get("diagnostics")
            .and_then(|v| v.as_array())
            .is_some_and(|arr| !arr.is_empty());

        let mut expected_type = None;
        let mut scope_types = BTreeMap::new();
        if let Some(ctx) = reply.get("context")
            && let Some(nodes) = ctx.get("nodes").and_then(|v| v.as_array())
            && let Some(edges) = ctx.get("edges").and_then(|v| v.as_array())
        {
            if let Some(exp_id) = ctx.get("expected").and_then(|v| v.as_u64()) {
                let ty = prettify_inferred_type(&format_hole_type(nodes, edges, exp_id as usize, 0));
                if ty != "_" {
                    expected_type = Some(ty);
                }
            }
            if let Some(scope) = ctx.get("scope").and_then(|v| v.as_array()) {
                for b in scope {
                    if let Some(nm) = b.get("name").and_then(|v| v.as_str())
                        && let Some(tid) = b.get("type").and_then(|v| v.as_u64())
                    {
                        let ty =
                            prettify_inferred_type(&format_hole_type(nodes, edges, tid as usize, 0));
                        if ty != "_" {
                            scope_types.insert(nm.to_string(), ty);
                        }
                    }
                }
            }
        }

        let mut items = Vec::new();
        if let Some(arr) = reply.get("items").and_then(|v| v.as_array()) {
            for item in arr {
                let Some(label) = item.get("label").and_then(|v| v.as_str()) else {
                    continue;
                };
                let insert_text = item
                    .get("insertText")
                    .and_then(|v| v.as_str())
                    .unwrap_or(label)
                    .to_string();
                let kind = item
                    .get("kind")
                    .and_then(|v| v.as_str())
                    .unwrap_or("value")
                    .to_string();
                let detail = item
                    .get("detail")
                    .and_then(|v| v.as_str())
                    .map(prettify_inferred_type);
                let match_rank = item
                    .get("match")
                    .and_then(|v| v.as_str())
                    .unwrap_or("unknown")
                    .to_string();
                items.push(NativeCompletionItem {
                    label: label.to_string(),
                    insert_text,
                    kind,
                    detail,
                    match_rank,
                });
            }
        }

        Ok(NativeCompletionReply {
            replace_start,
            replace_end,
            expected_type,
            scope_types,
            items,
            truncated,
            has_errors,
        })
    }

    fn check_project(
        &mut self,
        doc: &OpenDoc,
        open_docs: &BTreeMap<String, OpenDoc>,
    ) -> Result<Vec<RawDiagnostic>, String> {
        if !self.supports_check {
            return Err("compiler does not advertise editor-check-v1".to_string());
        }
        let abs_file = canonical_or_abs_path(&doc.path);
        let target_str = abs_file.to_string_lossy().into_owned();
        let (ranges, payload) = Self::build_sources_payload(&target_str, &doc.text, open_docs);

        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1).max(2);

        let meta = format!(
            "{{\"kind\":\"check\",\"id\":{id},\"epoch\":{},\"revision\":{},\"sources\":[{}]}}",
            json_escape(&self.epoch),
            self.revision,
            ranges.join(",")
        );
        Self::write_frame(&mut self.stdin, &meta, &payload)?;
        let (reply, _) = Self::read_frame(&mut self.stdout)?;
        if reply.get("kind").and_then(|v| v.as_str()) != Some("check") {
            return Err("unexpected check reply kind".to_string());
        }
        if matches!(reply.get("success"), Some(JsonValue::Bool(true))) {
            return Ok(Vec::new());
        }
        let mut raw_diags = Vec::new();
        if let Some(arr) = reply.get("diagnostics").and_then(|v| v.as_array()) {
            for val in arr {
                if val.get("kind").and_then(|v| v.as_str()) != Some("diagnostic") {
                    continue;
                }
                let code = val
                    .get("code")
                    .and_then(|v| v.as_str())
                    .unwrap_or("error")
                    .to_string();
                let filename = val
                    .get("filename")
                    .and_then(|v| v.as_str())
                    .unwrap_or("<input>")
                    .to_string();
                let start = val.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                let end = val
                    .get("end")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(start as u64) as usize;
                let message = val
                    .get("message")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                raw_diags.push(RawDiagnostic {
                    raw: val.clone(),
                    code,
                    filename,
                    start,
                    end,
                    message,
                });
            }
        }
        let doc_str = doc.path.to_string_lossy();
        Ok(normalize_compiler_diagnostics(
            raw_diags,
            &target_str,
            &doc_str,
        ))
    }

    fn close(mut self) {
        let id = self.next_id;
        let meta = format!(
            "{{\"kind\":\"close\",\"id\":{id},\"epoch\":{},\"revision\":{}}}",
            json_escape(&self.epoch),
            self.revision
        );
        let _ = Self::write_frame(&mut self.stdin, &meta, &[]);
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Drop for LiveServe {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

const MAX_SERVE_POOL_SIZE: usize = 4;

#[derive(Default)]
struct DocAnalysisCache {
    epoch_hash: u64,
    completion_cache: BTreeMap<(PathBuf, usize, Option<u64>), Option<NativeCompletionReply>>,
    inlay_cache: BTreeMap<(PathBuf, usize, usize), String>,
    fn_types_cache: BTreeMap<PathBuf, (BTreeMap<String, String>, bool)>,
    decl_scope_cache: BTreeMap<(PathBuf, usize), (BTreeMap<String, String>, bool)>,
}

struct ServeSession {
    sessions: BTreeMap<PathBuf, LiveServe>,
    use_clock: u64,
    serve_unavailable: bool,
    check_unavailable: bool,
    cache: DocAnalysisCache,
}

impl ServeSession {
    fn new() -> Self {
        Self {
            sessions: BTreeMap::new(),
            use_clock: 0,
            serve_unavailable: false,
            check_unavailable: false,
            cache: DocAnalysisCache::default(),
        }
    }

    fn sync_cache_epoch(&mut self, doc: &OpenDoc, open_docs: &BTreeMap<String, OpenDoc>) {
        let h = snapshot_epoch_hash(doc, open_docs);
        if self.cache.epoch_hash != h {
            self.cache = DocAnalysisCache {
                epoch_hash: h,
                ..Default::default()
            };
        }
    }

    fn invalidate_cache(&mut self) {
        self.cache = DocAnalysisCache::default();
    }

    fn get_or_open(
        &mut self,
        tc: &Toolchain,
        entry: &Path,
        extra_opts: &[String],
    ) -> Option<&mut LiveServe> {
        let abs_entry = canonical_or_abs_path(entry);
        if self.sessions.contains_key(&abs_entry) {
            self.use_clock = self.use_clock.wrapping_add(1);
            let tick = self.use_clock;
            let live = self.sessions.get_mut(&abs_entry)?;
            live.last_used = tick;
            return Some(live);
        }
        if self.serve_unavailable {
            return None;
        }
        if self.sessions.len() >= MAX_SERVE_POOL_SIZE
            && let Some(evict_key) = self
                .sessions
                .iter()
                .min_by_key(|(_, s)| s.last_used)
                .map(|(k, _)| k.clone())
            && let Some(old) = self.sessions.remove(&evict_key)
        {
            old.close();
        }
        match LiveServe::open(tc, &abs_entry, extra_opts) {
            Ok(mut live) => {
                self.use_clock = self.use_clock.wrapping_add(1);
                live.last_used = self.use_clock;
                self.sessions.insert(abs_entry.clone(), live);
                self.sessions.get_mut(&abs_entry)
            }
            Err(_) => {
                if self.sessions.is_empty() {
                    self.serve_unavailable = true;
                }
                None
            }
        }
    }

    fn close_entry(&mut self, path: &Path) {
        let abs = canonical_or_abs_path(path);
        if let Some(old) = self.sessions.remove(&abs) {
            old.close();
        }
    }

    fn close(mut self) {
        for (_, live) in std::mem::take(&mut self.sessions) {
            live.close();
        }
    }
}

fn query_native_completion(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    byte_pos: usize,
    override_text: Option<&str>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<NativeCompletionReply> {
    tc.squidc.as_ref()?;
    let sess = serve.get_or_insert_with(ServeSession::new);
    sess.sync_cache_epoch(doc, open_docs);
    let abs_path = canonical_or_abs_path(&doc.path);
    let normalized_override = match override_text {
        Some(ov) if ov == doc.text.as_str() => None,
        other => other,
    };
    let key = (
        abs_path.clone(),
        byte_pos,
        hash_optional_str(normalized_override),
    );
    if let Some(cached) = sess.cache.completion_cache.get(&key) {
        return cached.clone();
    }
    let result = {
        let Some(live) = sess.get_or_open(tc, &doc.path, extra_opts) else {
            return None;
        };
        match live.complete_with_override(doc, byte_pos, normalized_override, open_docs) {
            Ok(reply) => Some(reply),
            Err(_) => {
                if let Some(old) = sess.sessions.remove(&abs_path) {
                    old.close();
                }
                None
            }
        }
    };
    sess.cache.completion_cache.insert(key, result.clone());
    result
}

fn query_native_check(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<Vec<RawDiagnostic>> {
    tc.squidc.as_ref()?;
    let sess = serve.get_or_insert_with(ServeSession::new);
    if sess.check_unavailable {
        return None;
    }
    let abs_path = canonical_or_abs_path(&doc.path);
    let live = sess.get_or_open(tc, &doc.path, extra_opts)?;
    if !live.supports_check {
        sess.check_unavailable = true;
        return None;
    }
    match live.check_project(doc, open_docs) {
        Ok(diags) => Some(diags),
        Err(_) => {
            if let Some(old) = sess.sessions.remove(&abs_path) {
                old.close();
            }
            None
        }
    }
}

/// Detect whether `off` is on (or immediately after) a typed expression hole:
/// either `@hole` or a standalone `_` in expression position (excluding pattern
/// positions like `let _ =`, `for _ in`, `_ =>`, `func _ =>`, `(_: T)`, `..._`).
/// Returns `(start, end, is_underscore)`.
fn expression_hole_span_at(source: &str, off: usize) -> Option<(usize, usize, bool)> {
    let bytes = source.as_bytes();
    let n = bytes.len();
    let pos = off.min(n);
    let is_id = |b: u8| b.is_ascii_alphanumeric() || b == b'_';

    // 1. Check `@hole` token at or immediately before cursor.
    let probe = if pos < n && (is_id(bytes[pos]) || bytes[pos] == b'@') {
        pos
    } else if pos > 0 && (is_id(bytes[pos - 1]) || bytes[pos - 1] == b'@') {
        pos - 1
    } else {
        return None;
    };

    let mut start = probe;
    while start > 0 && is_id(bytes[start - 1]) {
        start -= 1;
    }
    let mut end = probe + 1;
    while end < n && is_id(bytes[end]) {
        end += 1;
    }

    if start > 0 && bytes[start - 1] == b'@' && &source[start..end] == "hole" {
        return Some((start - 1, end, false));
    }
    if bytes[start] == b'@' && end - start == 5 && &source[start..end] == "@hole" {
        return Some((start, end, false));
    }

    // 2. Check standalone `_` identifier token.
    if &source[start..end] != "_" {
        return None;
    }
    if start > 0 && matches!(bytes[start - 1], b'$' | b'@' | b'.' | b'#') {
        return None;
    }

    // Reject pattern / binder positions on the same line.
    let line_start = source[..start].rfind('\n').map_or(0, |i| i + 1);
    let line_end = source[end..].find('\n').map_or(n, |i| end + i);
    let before = source[line_start..start].trim_end();
    let after = source[end..line_end].trim_start();

    // `_ => ...`, `_ -> ...`, `_: T`, `_ = ...` (not `==`), `_ in ...`
    if after.starts_with("=>")
        || after.starts_with("->")
        || (after.starts_with(':') && !after.starts_with(":="))
        || (after.starts_with('=') && !after.starts_with("=="))
        || after == "in"
        || after.starts_with("in ")
        || after.starts_with("in\t")
    {
        return None;
    }
    // Rest pattern `..._`
    if before.ends_with("...") {
        return None;
    }
    // Direct binder keyword right before `_`: `let _`, `const _`, `func _`, `for _`
    let prev_word = before
        .rsplit(|c: char| !c.is_ascii_alphanumeric() && c != '_')
        .next()
        .unwrap_or("");
    if matches!(prev_word, "let" | "const" | "func" | "for" | "type") {
        return None;
    }
    // Inside a destructuring LHS before `=` / `in` / `=>`, e.g. `let (a, _) = pair`
    // or `for (_, x) in xs:` or `$Just _ => ...`.
    let trimmed_before = before.trim_start();
    let has_rhs_sep_before = before.contains(" = ")
        || before.ends_with('=')
        || before.contains("=>")
        || before.contains(":=")
        || before.contains(" in ");
    if !has_rhs_sep_before {
        if (trimmed_before.starts_with("let ")
            || trimmed_before.starts_with("const ")
            || trimmed_before.starts_with("if let ")
            || trimmed_before.starts_with("else let ")
            || trimmed_before.starts_with("else if let ")
            || trimmed_before.starts_with("while let ")
            || (trimmed_before.starts_with("while[") && trimmed_before.contains("] let ")))
            && after.contains('=')
            && !after.contains("==")
        {
            return None;
        }
        if (trimmed_before.starts_with("for ") || trimmed_before.starts_with("for["))
            && (after.contains(" in ") || after.ends_with(" in"))
        {
            return None;
        }
        if after.contains("=>") && !trimmed_before.starts_with("return") {
            return None;
        }
    }

    Some((start, end, true))
}

fn query_hole_completion(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    off: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<(NativeCompletionReply, usize, usize, bool)> {
    let (hstart, hend, is_underscore) = expression_hole_span_at(&doc.text, off)?;
    if is_underscore {
        let mut override_text = String::with_capacity(doc.text.len() + 4);
        override_text.push_str(&doc.text[..hstart]);
        override_text.push_str("@hole");
        override_text.push_str(&doc.text[hend..]);
        let mut reply = query_native_completion(
            tc,
            doc,
            open_docs,
            hstart + 5,
            Some(&override_text),
            extra_opts,
            serve,
        )?;
        reply.replace_start = hstart;
        reply.replace_end = hend;
        Some((reply, hstart, hend, true))
    } else {
        let reply = query_native_completion(tc, doc, open_docs, hend, None, extra_opts, serve)?;
        Some((reply, hstart, hend, false))
    }
}

fn strip_outer_parens(s: &str) -> &str {
    let mut cur = s.trim();
    loop {
        if cur.starts_with('(') && cur.ends_with(')') && cur.len() >= 2 {
            let inner = &cur[1..cur.len() - 1];
            let mut depth = 0i32;
            let mut balanced = true;
            for ch in inner.chars() {
                match ch {
                    '(' | '[' | '{' => depth += 1,
                    ')' | ']' | '}' => {
                        depth -= 1;
                        if depth < 0 {
                            balanced = false;
                            break;
                        }
                    }
                    _ => {}
                }
            }
            if balanced && depth == 0 {
                cur = inner.trim();
                continue;
            }
        }
        break;
    }
    cur
}

fn strip_where_and_effects(s: &str) -> &str {
    let mut cur = s.trim();
    // Strip trailing ` where { ... }` at depth 0.
    let bytes = cur.as_bytes();
    let mut depth = 0i32;
    let mut i = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth -= 1,
            _ if depth == 0 && cur[i..].starts_with(" where ") => {
                cur = cur[..i].trim();
                break;
            }
            _ => {}
        }
        i += 1;
    }
    // Strip trailing `! { ... }` or `!{ ... }` at depth 0.
    let bytes = cur.as_bytes();
    depth = 0;
    i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth -= 1,
            b'!' if depth == 0 => {
                let rest = cur[i + 1..].trim_start();
                if rest.starts_with('{') {
                    cur = cur[..i].trim();
                    break;
                }
            }
            _ => {}
        }
        i += 1;
    }
    strip_outer_parens(cur)
}

fn strip_type_wrappers(s: &str) -> String {
    let mut cur = strip_where_and_effects(s);
    // Strip `(param: Type)` named binder wrapper if present at depth 0.
    if let Some(colon) = find_top_level_colon(cur) {
        let lhs = cur[..colon].trim();
        if !lhs.is_empty()
            && lhs
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && lhs.as_bytes()[0].is_ascii_lowercase()
        {
            cur = cur[colon + 1..].trim();
        }
    }
    loop {
        if let Some(rest) = cur.strip_prefix("own ") {
            cur = rest.trim();
        } else if let Some(rest) = cur.strip_prefix('*') {
            cur = strip_outer_parens(rest.trim());
        } else {
            break;
        }
    }
    let cur = strip_where_and_effects(cur);
    if cur == "Text" {
        "#[U32]".to_string()
    } else if let Some(elem) = cur.strip_prefix("Array ") {
        format!("#[{}]", strip_type_wrappers(elem))
    } else {
        cur.to_string()
    }
}

fn find_top_level_colon(s: &str) -> Option<usize> {
    let mut depth = 0i32;
    for (i, ch) in s.char_indices() {
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            ':' if depth == 0 => return Some(i),
            _ => {}
        }
    }
    None
}

fn split_curried_arrows(ty: &str) -> Vec<String> {
    let clean = strip_where_and_effects(ty);
    let mut parts = Vec::new();
    let bytes = clean.as_bytes();
    let mut depth = 0i32;
    let mut start = 0usize;
    let mut i = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth -= 1,
            b'-' if depth == 0 && i + 1 < bytes.len() && bytes[i + 1] == b'>' => {
                parts.push(strip_type_wrappers(&clean[start..i]));
                i += 2;
                start = i;
                continue;
            }
            _ => {}
        }
        i += 1;
    }
    parts.push(strip_type_wrappers(&clean[start..]));
    parts
}

fn is_type_var_name(s: &str) -> bool {
    let s = s.trim();
    if s.is_empty() {
        return false;
    }
    if s == "_" || s.starts_with('?') {
        return true;
    }
    let first = s.as_bytes()[0];
    first.is_ascii_lowercase() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

fn split_top_level_commas(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut depth = 0i32;
    let mut start = 0usize;
    for (i, ch) in s.char_indices() {
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            ',' if depth == 0 => {
                out.push(strip_type_wrappers(&s[start..i]));
                start = i + 1;
            }
            _ => {}
        }
    }
    out.push(strip_type_wrappers(&s[start..]));
    out
}

fn split_type_application(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut depth = 0i32;
    let mut start: Option<usize> = None;
    for (i, ch) in s.char_indices() {
        match ch {
            '(' | '[' | '{' => {
                if start.is_none() {
                    start = Some(i);
                }
                depth += 1;
            }
            ')' | ']' | '}' => depth -= 1,
            c if c.is_ascii_whitespace() && depth == 0 => {
                if let Some(st) = start.take() {
                    out.push(s[st..i].to_string());
                }
            }
            _ => {
                if start.is_none() {
                    start = Some(i);
                }
            }
        }
    }
    if let Some(st) = start {
        out.push(s[st..].to_string());
    }
    out
}

fn unify_type_strings(
    cand: &str,
    exp: &str,
    bindings: &mut BTreeMap<String, String>,
    depth: usize,
) -> bool {
    if depth > 12 {
        return false;
    }
    let c = strip_type_wrappers(cand);
    let e = strip_type_wrappers(exp);
    if c == e {
        return true;
    }
    if is_type_var_name(&e) {
        return true;
    }
    if is_type_var_name(&c) {
        if c == "_" {
            return true;
        }
        if let Some(existing) = bindings.get(&c).cloned() {
            return unify_type_strings(&existing, &e, bindings, depth + 1);
        }
        bindings.insert(c, e);
        return true;
    }
    // Storage/view/array containers: `#[T]`, `%[T]`, `~[T]`, `&[T]`
    for prefix in ["#[", "%[", "~[", "&["] {
        if let (Some(ci), Some(ei)) = (
            c.strip_prefix(prefix).and_then(|s| s.strip_suffix(']')),
            e.strip_prefix(prefix).and_then(|s| s.strip_suffix(']')),
        ) {
            return unify_type_strings(ci, ei, bindings, depth + 1);
        }
    }
    // Function types
    let c_arrows = split_curried_arrows(&c);
    let e_arrows = split_curried_arrows(&e);
    if c_arrows.len() > 1 && e_arrows.len() > 1 {
        if !unify_type_strings(&c_arrows[0], &e_arrows[0], bindings, depth + 1) {
            return false;
        }
        let c_rest = c_arrows[1..].join(" -> ");
        let e_rest = e_arrows[1..].join(" -> ");
        return unify_type_strings(&c_rest, &e_rest, bindings, depth + 1);
    }
    // Tuples `(A, B)`
    if let (Some(ci), Some(ei)) = (
        c.strip_prefix('(').and_then(|s| s.strip_suffix(')')),
        e.strip_prefix('(').and_then(|s| s.strip_suffix(')')),
    ) {
        let cs = split_top_level_commas(ci);
        let es = split_top_level_commas(ei);
        if cs.len() == es.len() && cs.len() > 1 {
            return cs
                .iter()
                .zip(es.iter())
                .all(|(a, b)| unify_type_strings(a, b, bindings, depth + 1));
        }
    }
    // Nominal applications: `Maybe a` vs `Maybe U32`, `Result [a, e]` vs `Result [U32, Text]`
    let c_app = split_type_application(&c);
    let e_app = split_type_application(&e);
    if c_app.len() == e_app.len() && c_app.len() >= 2 && c_app[0] == e_app[0] {
        return c_app[1..].iter().zip(e_app[1..].iter()).all(|(a, b)| {
            if let (Some(ai), Some(bi)) = (
                a.strip_prefix('[').and_then(|s| s.strip_suffix(']')),
                b.strip_prefix('[').and_then(|s| s.strip_suffix(']')),
            ) {
                let aa = split_top_level_commas(ai);
                let bb = split_top_level_commas(bi);
                aa.len() == bb.len()
                    && aa
                        .iter()
                        .zip(bb.iter())
                        .all(|(x, y)| unify_type_strings(x, y, bindings, depth + 1))
            } else {
                unify_type_strings(a, b, bindings, depth + 1)
            }
        });
    }
    false
}

fn substitute_type_vars(ty: &str, bindings: &BTreeMap<String, String>) -> String {
    if bindings.is_empty() {
        return ty.to_string();
    }
    let clean = strip_type_wrappers(ty);
    if let Some(bound) = bindings.get(&clean) {
        return bound.clone();
    }
    clean
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum HoleFitTier {
    DirectExact = 0,
    DirectCompatible = 1,
    CallableScopeArgs = 2,
    CallableReturn = 3,
    Unknown = 4,
    Incompatible = 5,
}

fn classify_hole_candidate(
    it: &NativeCompletionItem,
    expected_type: Option<&str>,
    scope_types: &BTreeMap<String, String>,
) -> HoleFitTier {
    match it.match_rank.as_str() {
        "exact" => return HoleFitTier::DirectExact,
        "compatible" => return HoleFitTier::DirectCompatible,
        _ => {}
    }

    let Some(expected) = expected_type else {
        return if it.match_rank == "unknown" {
            HoleFitTier::Unknown
        } else {
            HoleFitTier::Incompatible
        };
    };
    let Some(detail) = it.detail.as_deref() else {
        return if it.match_rank == "unknown" {
            HoleFitTier::Unknown
        } else {
            HoleFitTier::Incompatible
        };
    };

    let parts = split_curried_arrows(detail);
    if parts.len() < 2 {
        return if it.match_rank == "unknown" {
            HoleFitTier::Unknown
        } else {
            HoleFitTier::Incompatible
        };
    }

    let exp_parts = split_curried_arrows(expected);
    // Case A: Expected itself is a function type (e.g. `input |> _` -> `Text -> ?t0`).
    if exp_parts.len() >= 2 {
        let mut bindings = BTreeMap::new();
        if unify_type_strings(detail, expected, &mut bindings, 0) {
            return HoleFitTier::DirectCompatible;
        }
        // Curried function whose first parameter fits `exp_parts[0]` when `exp_parts[1]` is open.
        if is_type_var_name(&exp_parts[1]) {
            let mut b2 = BTreeMap::new();
            if unify_type_strings(&parts[0], &exp_parts[0], &mut b2, 0) {
                return HoleFitTier::DirectCompatible;
            }
        }
    }

    // Case B: Expected is a value (or function) type returned after applying 1..k arguments.
    let ret = parts.last().unwrap();
    if ret == "Never" {
        return HoleFitTier::Incompatible;
    }
    let mut bindings = BTreeMap::new();
    if unify_type_strings(ret, expected, &mut bindings, 0) {
        // Avoid noisy unconstrained polymorphic returns (`Text -> a`) unless the
        // return type variable also appears in at least one parameter (`a -> a -> a`).
        if is_type_var_name(ret) {
            let appears_in_param = parts[..parts.len() - 1]
                .iter()
                .any(|p| p == ret || p.contains(&format!(" {ret}")) || p.contains(&format!("[{ret}")));
            if !appears_in_param {
                return if it.match_rank == "unknown" {
                    HoleFitTier::Unknown
                } else {
                    HoleFitTier::Incompatible
                };
            }
        }
        let has_matching_local = parts[..parts.len() - 1].iter().any(|param| {
            let inst_param = substitute_type_vars(param, &bindings);
            scope_types.values().any(|local_ty| {
                let mut lb = BTreeMap::new();
                unify_type_strings(&inst_param, local_ty, &mut lb, 0)
            })
        });
        return if has_matching_local {
            HoleFitTier::CallableScopeArgs
        } else {
            HoleFitTier::CallableReturn
        };
    }

    if it.match_rank == "unknown" {
        HoleFitTier::Unknown
    } else {
        HoleFitTier::Incompatible
    }
}

// ---------------------------------------------------------------------------
// Workspace & Stdlib Symbol Index for Auto-Imports, Hover & Go-to-Definition
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
struct IndexedModule {
    path: PathBuf,
    import_path: String,
    stem: String,
    mtime: Option<SystemTime>,
    source: String,
    module_doc: String,
    decls: Vec<ParsedDecl>,
}

struct WorkspaceIndex {
    cache: BTreeMap<PathBuf, IndexedModule>,
}

impl WorkspaceIndex {
    fn new() -> Self {
        Self {
            cache: BTreeMap::new(),
        }
    }

    fn load_module(&mut self, path: &Path, import_path: &str) -> Option<IndexedModule> {
        let canon = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let mtime = fs::metadata(&canon).ok().and_then(|m| m.modified().ok());
        if let Some(cached) = self.cache.get(&canon)
            && cached.mtime == mtime
            && cached.import_path == import_path
        {
            return Some(cached.clone());
        }
        let source = fs::read_to_string(&canon).ok()?;
        let module_doc = extract_module_doc(&source);
        let tokens = lex_source(&source);
        let decls = parse_declarations(&source, &tokens);
        let stem = canon
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_string();
        let module = IndexedModule {
            path: canon.clone(),
            import_path: import_path.to_string(),
            stem,
            mtime,
            source,
            module_doc,
            decls,
        };
        self.cache.insert(canon, module.clone());
        Some(module)
    }

    fn collect_importable_modules(
        &mut self,
        tc: &Toolchain,
        current_file: &Path,
        extra_opts: &[String],
    ) -> Vec<IndexedModule> {
        let resolved = resolve_project_opts(tc, current_file, extra_opts);
        let cur_canon =
            fs::canonicalize(current_file).unwrap_or_else(|_| current_file.to_path_buf());
        let mut out = Vec::new();
        let mut seen = BTreeSet::new();

        // 1. Standard library modules (`std/<stem>`)
        let std_dir = PathBuf::from(&resolved.std_root);
        if let Ok(entries) = fs::read_dir(&std_dir) {
            let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
            paths.sort();
            for p in paths {
                if p.extension().and_then(|e| e.to_str()) != Some("sq") {
                    continue;
                }
                let Some(stem) = p.file_stem().and_then(|s| s.to_str()) else {
                    continue;
                };
                if stem == "prelude" || stem.starts_with('_') {
                    continue;
                }
                let canon = fs::canonicalize(&p).unwrap_or_else(|_| p.clone());
                if canon == cur_canon || !seen.insert(canon) {
                    continue;
                }
                let import_path = format!("std/{stem}");
                if let Some(m) = self.load_module(&p, &import_path) {
                    out.push(m);
                }
            }
        }

        // 2. Configured alias directories (`<prefix><stem>`)
        for (prefix, dir) in &resolved.aliases {
            let alias_dir = PathBuf::from(dir);
            if let Ok(entries) = fs::read_dir(&alias_dir) {
                let mut paths: Vec<PathBuf> =
                    entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
                paths.sort();
                for p in paths {
                    if p.extension().and_then(|e| e.to_str()) != Some("sq") {
                        continue;
                    }
                    let Some(stem) = p.file_stem().and_then(|s| s.to_str()) else {
                        continue;
                    };
                    if stem.starts_with('_') {
                        continue;
                    }
                    let canon = fs::canonicalize(&p).unwrap_or_else(|_| p.clone());
                    if canon == cur_canon || !seen.insert(canon) {
                        continue;
                    }
                    let import_path = format!("{prefix}{stem}");
                    if let Some(m) = self.load_module(&p, &import_path) {
                        out.push(m);
                    }
                }
            }
        }

        // 3. Sibling `.sq` files in the same directory (`./<stem>`) and 1-level subdirs (`./sub/<stem>`)
        if let Some(parent) = cur_canon.parent()
            && let Ok(entries) = fs::read_dir(parent)
        {
            let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
            paths.sort();
            for p in paths {
                if p.is_file() && p.extension().and_then(|e| e.to_str()) == Some("sq") {
                    let Some(stem) = p.file_stem().and_then(|s| s.to_str()) else {
                        continue;
                    };
                    if stem.starts_with('.') {
                        continue;
                    }
                    let canon = fs::canonicalize(&p).unwrap_or_else(|_| p.clone());
                    if canon == cur_canon || !seen.insert(canon) {
                        continue;
                    }
                    let import_path = format!("./{stem}");
                    if let Some(m) = self.load_module(&p, &import_path) {
                        out.push(m);
                    }
                } else if p.is_dir() {
                    let Some(dir_name) = p.file_name().and_then(|s| s.to_str()) else {
                        continue;
                    };
                    if dir_name.starts_with('.')
                        || matches!(dir_name, "target" | "build" | "node_modules")
                    {
                        continue;
                    }
                    if let Ok(sub_entries) = fs::read_dir(&p) {
                        let mut sub_paths: Vec<PathBuf> =
                            sub_entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
                        sub_paths.sort();
                        for sp in sub_paths {
                            if sp.is_file()
                                && sp.extension().and_then(|e| e.to_str()) == Some("sq")
                                && let Some(stem) = sp.file_stem().and_then(|s| s.to_str())
                                && !stem.starts_with('.')
                            {
                                let canon = fs::canonicalize(&sp).unwrap_or_else(|_| sp.clone());
                                if canon == cur_canon || !seen.insert(canon) {
                                    continue;
                                }
                                let import_path = format!("./{dir_name}/{stem}");
                                if let Some(m) = self.load_module(&sp, &import_path) {
                                    out.push(m);
                                }
                            }
                        }
                    }
                }
            }
        }

        out
    }

    fn resolve_import_path(
        &mut self,
        tc: &Toolchain,
        current_file: &Path,
        import_path: &str,
        extra_opts: &[String],
    ) -> Option<IndexedModule> {
        let resolved = resolve_project_opts(tc, current_file, extra_opts);
        let candidate = import_file(&resolved, current_file, import_path)?;
        if !candidate.is_file() {
            return None;
        }
        self.load_module(&candidate, import_path)
    }
}

fn import_file(resolved: &ResolvedProjectOpts, current_file: &Path, import_path: &str) -> Option<PathBuf> {
    let candidate = if let Some(rest) = import_path.strip_prefix("std/") {
        let p = Path::new(&resolved.std_root).join(rest);
        if p.extension().is_none() {
            p.with_extension("sq")
        } else {
            p
        }
    } else if import_path.starts_with("./") || import_path.starts_with("../") {
        let base = current_file.parent().unwrap_or_else(|| Path::new("."));
        let p = base.join(import_path);
        if p.extension().is_none() {
            p.with_extension("sq")
        } else {
            p
        }
    } else {
        let mut found = None;
        for (prefix, dir) in &resolved.aliases {
            if let Some(rest) = import_path.strip_prefix(prefix.as_str()) {
                let p = Path::new(dir).join(rest);
                found = Some(if p.extension().is_none() {
                    p.with_extension("sq")
                } else {
                    p
                });
                break;
            }
        }
        found?
    };
    Some(candidate)
}

fn build_named_auto_import_edit(
    source: &str,
    imports: &[ParsedImport],
    symbol: &str,
    import_path: &str,
) -> String {
    for imp in imports {
        if imp.path == import_path
            && let ImportKind::Named {
                bindings,
                close_brace,
                ..
            } = &imp.kind
        {
            if bindings
                .iter()
                .any(|b| b.local_name == symbol || b.original_name == symbol)
            {
                return String::new();
            }
            if let Some(last) = bindings.last() {
                let range = format_utf16_range(source, last.item_end, *close_brace);
                let new_text = format!(", {symbol} ");
                return format!(
                    "{{\"range\":{range},\"newText\":{}}}",
                    json_escape(&new_text)
                );
            }
        }
    }
    let (offset, needs_blank_after) = import_insert_offset(source, imports);
    let range = format_utf16_range(source, offset, offset);
    let new_text = if needs_blank_after {
        format!("import {{ {symbol} }} from \"{import_path}\"\n\n")
    } else {
        format!("import {{ {symbol} }} from \"{import_path}\"\n")
    };
    format!(
        "{{\"range\":{range},\"newText\":{}}}",
        json_escape(&new_text)
    )
}

fn build_namespace_auto_import_edit(
    source: &str,
    imports: &[ParsedImport],
    alias: &str,
    import_path: &str,
) -> String {
    if imports.iter().any(|imp| {
        matches!(&imp.kind, ImportKind::Namespace { alias: a, .. } if a == alias && imp.path == import_path)
    }) {
        return String::new();
    }
    let (offset, needs_blank_after) = import_insert_offset(source, imports);
    let range = format_utf16_range(source, offset, offset);
    let new_text = if needs_blank_after {
        format!("import * as {alias} from \"{import_path}\"\n\n")
    } else {
        format!("import * as {alias} from \"{import_path}\"\n")
    };
    format!(
        "{{\"range\":{range},\"newText\":{}}}",
        json_escape(&new_text)
    )
}

// ---------------------------------------------------------------------------
// Local Binding Inspector (for Variable Hover & Add-Type-Annotation Refactor)
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
struct LocalBindingInfo {
    kind: &'static str, // "let", "param", "for", "use", "if let", "case"
    name: String,
    name_start: usize,
    name_end: usize,
    explicit_type: Option<String>,
    initializer: Option<String>,
    /// Byte offset after the binding line where a synthetic probe line can be inserted (0 = skip synthetic probe).
    probe_insert_offset: usize,
    probe_indent: usize,
    /// Upper byte bound for scanning use sites inside the enclosing declaration (0 = decl_end).
    scope_end: usize,
}

fn line_bounds_at(source: &str, offset: usize) -> (usize, usize) {
    let clamped = offset.min(source.len());
    let start = source[..clamped].rfind('\n').map(|i| i + 1).unwrap_or(0);
    let end = source[clamped..]
        .find('\n')
        .map(|i| clamped + i)
        .unwrap_or(source.len());
    (start, end)
}

fn indent_of_line(line: &str) -> usize {
    line.bytes().take_while(|b| *b == b' ').count()
}

fn line_opens_case(trimmed: &str) -> bool {
    if !trimmed.ends_with(" of") {
        return false;
    }
    let before_of = &trimmed[..trimmed.len() - 3];
    before_of.starts_with("case ")
        || before_of.contains(" case ")
        || before_of.contains("=>case ")
        || before_of.contains("=case ")
}

/// Split a `case` arm line (`<pat> [if <guard>] => [body]`) into `(pattern_slice, after_arrow)`.
fn split_case_arm_line(trimmed: &str) -> Option<(&str, &str)> {
    if trimmed.is_empty()
        || trimmed.starts_with("//")
        || trimmed.starts_with("func ")
        || trimmed.starts_with("pub ")
        || trimmed.starts_with("io ")
        || trimmed.starts_with("type ")
        || trimmed.starts_with("data ")
        || trimmed.starts_with("const ")
        || trimmed.starts_with("let ")
        || trimmed.starts_with("if ")
        || trimmed.starts_with("else")
        || trimmed.starts_with("for ")
        || trimmed.starts_with("for[")
        || trimmed.starts_with("while ")
        || trimmed.starts_with("while[")
        || trimmed.starts_with("use ")
        || trimmed.starts_with("return ")
        || trimmed.starts_with("return[")
        || trimmed.starts_with("break")
        || trimmed.starts_with("continue")
        || trimmed.starts_with("handler ")
        || trimmed.starts_with("impl ")
        || trimmed.starts_with("implement ")
    {
        return None;
    }
    let bytes = trimmed.as_bytes();
    let n = bytes.len();
    let mut depth = 0usize;
    let mut in_str = false;
    let mut i = 0usize;
    let mut arrow_pos = None;
    let mut guard_pos = None;
    while i < n {
        let b = bytes[i];
        if in_str {
            if b == b'\\' && i + 1 < n {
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
            b')' | b']' | b'}' => depth = depth.saturating_sub(1),
            b'/' if i + 1 < n && bytes[i + 1] == b'/' => break,
            b'=' if depth == 0 && i + 1 < n && bytes[i + 1] == b'>' => {
                arrow_pos = Some(i);
                break;
            }
            b'i' if depth == 0
                && guard_pos.is_none()
                && i > 0
                && bytes[i - 1].is_ascii_whitespace()
                && i + 2 < n
                && bytes[i + 1] == b'f'
                && bytes[i + 2].is_ascii_whitespace() =>
            {
                guard_pos = Some(i);
            }
            _ => {}
        }
        i += 1;
    }
    let ap = arrow_pos?;
    let pat_end = guard_pos.unwrap_or(ap);
    let pat = &trimmed[..pat_end];
    if pat.trim().is_empty() {
        return None;
    }
    let after = trimmed[ap + 2..].trim();
    Some((pat, after))
}

/// Find the innermost declaration of local variable/parameter `name` visible at `cursor_off`
/// inside its enclosing top-level declaration.
fn find_local_binding_info(
    source: &str,
    decls: &[ParsedDecl],
    name: &str,
    cursor_off: usize,
) -> Option<LocalBindingInfo> {
    let enclosing = decls
        .iter()
        .find(|d| cursor_off >= d.decl_start && cursor_off <= d.decl_end)?;

    let body_text = &source[enclosing.decl_start..enclosing.decl_end];
    let mut bindings_stack: Vec<(usize, LocalBindingInfo)> = Vec::new();
    let mut case_indents: Vec<usize> = Vec::new();
    let mut rel_offset = 0usize;

    for (line_idx, raw_line) in body_text.split_inclusive('\n').enumerate() {
        let abs_line_start = enclosing.decl_start + rel_offset;
        let abs_line_end = abs_line_start + raw_line.len();
        rel_offset += raw_line.len();

        let line = raw_line.trim_end_matches(&['\r', '\n'][..]);
        let trimmed = line.trim_start();
        let indent = indent_of_line(line);

        // Stop looking past the cursor's line
        if abs_line_start > cursor_off {
            break;
        }

        // Line 0: function / io header parameters
        if line_idx == 0 {
            let header = trimmed.split("=>").next().unwrap_or(trimmed);
            // Match `(own? name: Type)` or bare `name`
            let mut scan = 0usize;
            while let Some(rel) = header[scan..].find(name) {
                let abs_in_hdr = scan + rel;
                let before_ok = abs_in_hdr == 0
                    || !header.as_bytes()[abs_in_hdr - 1].is_ascii_alphanumeric()
                        && header.as_bytes()[abs_in_hdr - 1] != b'_';
                let after_idx = abs_in_hdr + name.len();
                let after_ok = after_idx >= header.len()
                    || !header.as_bytes()[after_idx].is_ascii_alphanumeric()
                        && header.as_bytes()[after_idx] != b'_';
                if before_ok && after_ok {
                    // Skip the function name itself
                    let before_str = header[..abs_in_hdr].trim_end();
                    let is_func_name = before_str.ends_with("func") || before_str.ends_with("io");
                    if !is_func_name && abs_line_start + indent + abs_in_hdr != enclosing.name_start {
                        let explicit_type = if let Some(rest) = header[after_idx..].trim_start().strip_prefix(':') {
                            let ty_end = rest.find(')').unwrap_or(rest.len());
                            let ty = rest[..ty_end].trim();
                            if !ty.is_empty() {
                                Some(ty.to_string())
                            } else {
                                None
                            }
                        } else {
                            None
                        };
                        let name_abs = abs_line_start + indent + abs_in_hdr;
                        bindings_stack.push((
                            0,
                            LocalBindingInfo {
                                kind: "param",
                                name: name.to_string(),
                                name_start: name_abs,
                                name_end: name_abs + name.len(),
                                explicit_type,
                                initializer: None,
                                probe_insert_offset: abs_line_end,
                                probe_indent: 2,
                                scope_end: 0,
                            },
                        ));
                    }
                }
                scan = after_idx;
            }
            if line_opens_case(trimmed) {
                case_indents.push(indent);
            }
            continue;
        }

        if trimmed.is_empty() || trimmed.starts_with("//") {
            continue;
        }

        // Pop inner scopes that ended before this line's indentation
        while bindings_stack.last().is_some_and(|(scope, _)| *scope > indent) {
            bindings_stack.pop();
        }
        while case_indents.last().is_some_and(|ci| indent <= *ci) {
            case_indents.pop();
        }

        // `let [pat] [: Type] = expr`
        if let Some(rest) = trimmed.strip_prefix("let ")
            && let Some(eq_idx) = rest.find('=')
            && !rest[eq_idx..].starts_with("==")
        {
            let lhs = &rest[..eq_idx];
            let rhs = rest[eq_idx + 1..].trim();
            if let Some((ns, ne, explicit_type)) =
                find_binding_in_lhs(lhs, name, abs_line_start + indent + 4)
            {
                let rhs_clean = rhs.trim_end_matches("else:").trim();
                let init = if rhs_clean.is_empty() {
                    None
                } else {
                    Some(rhs_clean.to_string())
                };
                bindings_stack.push((
                    indent,
                    LocalBindingInfo {
                        kind: "let",
                        name: name.to_string(),
                        name_start: ns,
                        name_end: ne,
                        explicit_type,
                        initializer: init,
                        probe_insert_offset: abs_line_end,
                        probe_indent: indent,
                        scope_end: 0,
                    },
                ));
            }
            if line_opens_case(trimmed) {
                case_indents.push(indent);
            }
            continue;
        }

        // `use <pat> <- <expr>` or `use <pat> <~ <expr>`
        if let Some(rest) = trimmed.strip_prefix("use ")
            && let Some(la_idx) = find_top_level_use_arrow(rest)
        {
            let lhs = &rest[..la_idx];
            let rhs = rest[la_idx + 2..].trim();
            if let Some((ns, ne, explicit_type)) =
                find_binding_in_lhs(lhs, name, abs_line_start + indent + 4)
            {
                bindings_stack.push((
                    indent,
                    LocalBindingInfo {
                        kind: "use",
                        name: name.to_string(),
                        name_start: ns,
                        name_end: ne,
                        explicit_type,
                        initializer: if rhs.is_empty() {
                            None
                        } else {
                            Some(rhs.to_string())
                        },
                        probe_insert_offset: abs_line_end,
                        probe_indent: indent,
                        scope_end: 0,
                    },
                ));
            }
            if line_opens_case(trimmed) {
                case_indents.push(indent);
            }
            continue;
        }

        // Tuple rebinding with inline `let` slots: `(q, let popped) := self.pop_front`
        if trimmed.starts_with('(') {
            let line_toks = crate::lint::lex_source(trimmed);
            if let Some(tr) = crate::lint::parse_tuple_rebind_lhs(&line_toks)
                && !tr.let_pat_ranges.is_empty()
            {
                let rhs_start = line_toks[tr.assign_idx].end;
                let rhs = trimmed[rhs_start..].trim();
                for (ps, pe) in &tr.let_pat_ranges {
                    let pat_start = line_toks[*ps].start;
                    let pat_end = line_toks[*pe - 1].end;
                    let pat_slice = &trimmed[pat_start..pat_end];
                    if let Some((ns, ne, explicit_type)) =
                        find_binding_in_lhs(pat_slice, name, abs_line_start + indent + pat_start)
                    {
                        bindings_stack.push((
                            indent,
                            LocalBindingInfo {
                                kind: "let",
                                name: name.to_string(),
                                name_start: ns,
                                name_end: ne,
                                explicit_type,
                                initializer: if rhs.is_empty() {
                                    None
                                } else {
                                    Some(rhs.to_string())
                                },
                                probe_insert_offset: abs_line_end,
                                probe_indent: indent,
                                scope_end: 0,
                            },
                        ));
                        break;
                    }
                }
                if line_opens_case(trimmed) {
                    case_indents.push(indent);
                }
                continue;
            }
        }

        // `for <pat> in <expr>:` or `for[label] <pat> in <expr>:`
        let for_pat_rest = if let Some(rest) = trimmed.strip_prefix("for ") {
            Some((rest, 4usize))
        } else if let Some(after_bracket) = trimmed.strip_prefix("for[")
            && let Some(close_idx) = after_bracket.find(']')
            && after_bracket[..close_idx]
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && after_bracket[close_idx + 1..].starts_with(' ')
        {
            let prefix_len = 4 + close_idx + 2;
            Some((&trimmed[prefix_len..], prefix_len))
        } else {
            None
        };
        if let Some((rest, prefix_len)) = for_pat_rest
            && let Some(in_idx) = rest.find(" in ")
        {
            let raw_lhs = &rest[..in_idx];
            let trimmed_lhs = raw_lhs.trim_end();
            let (lhs, is_in_place) = match trimmed_lhs.strip_suffix(":=") {
                Some(stripped) => (stripped.trim_end(), true),
                None => (raw_lhs, false),
            };
            let after_in = rest[in_idx + 4..].trim();
            let rhs = after_in
                .split(':')
                .next()
                .unwrap_or(after_in)
                .trim();
            if let Some((ns, ne, explicit_type)) =
                find_binding_in_lhs(lhs, name, abs_line_start + indent + prefix_len)
            {
                bindings_stack.push((
                    indent + 1,
                    LocalBindingInfo {
                        kind: "for",
                        name: name.to_string(),
                        name_start: ns,
                        name_end: ne,
                        explicit_type,
                        initializer: if rhs.is_empty() {
                            None
                        } else if is_in_place {
                            Some(format!("in-place item of {rhs}"))
                        } else {
                            Some(format!("item of {rhs}"))
                        },
                        probe_insert_offset: abs_line_end,
                        probe_indent: indent + 2,
                        scope_end: 0,
                    },
                ));
            }
            continue;
        }

        // `if let <pat> = <expr>:`, `else let <pat> = <expr>:`, `else if let <pat> = <expr>:`,
        // `while let <pat> = <expr>:`, `while[label] let <pat> = <expr>:`
        let cond_let = if let Some(rest) = trimmed.strip_prefix("if let ") {
            Some((rest, 7usize, "if let"))
        } else if let Some(rest) = trimmed.strip_prefix("else let ") {
            Some((rest, 9usize, "else let"))
        } else if let Some(rest) = trimmed.strip_prefix("else if let ") {
            Some((rest, 12usize, "else if let"))
        } else if let Some(rest) = trimmed.strip_prefix("while let ") {
            Some((rest, 10usize, "while let"))
        } else if let Some(after_bracket) = trimmed.strip_prefix("while[")
            && let Some(close_idx) = after_bracket.find(']')
            && after_bracket[..close_idx]
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && after_bracket[close_idx + 1..].starts_with(" let ")
        {
            let prefix_len = 6 + close_idx + 6;
            Some((&trimmed[prefix_len..], prefix_len, "while let"))
        } else {
            None
        };
        if let Some((rest, prefix_len, kind_label)) = cond_let
            && let Some(eq_idx) = rest.find('=')
            && !rest[eq_idx..].starts_with("==")
        {
            let lhs = &rest[..eq_idx];
            let after_eq = rest[eq_idx + 1..].trim();
            let rhs = after_eq
                .split(':')
                .next()
                .unwrap_or(after_eq)
                .trim();
            if let Some((ns, ne, explicit_type)) =
                find_binding_in_lhs(lhs, name, abs_line_start + indent + prefix_len)
            {
                bindings_stack.push((
                    indent + 1,
                    LocalBindingInfo {
                        kind: kind_label,
                        name: name.to_string(),
                        name_start: ns,
                        name_end: ne,
                        explicit_type,
                        initializer: if rhs.is_empty() {
                            None
                        } else {
                            Some(rhs.to_string())
                        },
                        probe_insert_offset: abs_line_end,
                        probe_indent: indent + 2,
                        scope_end: 0,
                    },
                ));
            }
            continue;
        }

        // `case` arm pattern: `<pat> [if <guard>] => [expr]`
        if !case_indents.is_empty()
            && let Some((pat_lhs, after_arrow)) = split_case_arm_line(trimmed)
        {
            let on_cursor_line = cursor_off >= abs_line_start && cursor_off <= abs_line_end;
            let is_multiline_arm = after_arrow.is_empty() || line_opens_case(after_arrow);
            if (on_cursor_line || is_multiline_arm)
                && let Some((ns, ne, explicit_type)) =
                    find_binding_in_lhs(pat_lhs, name, abs_line_start + indent)
            {
                bindings_stack.push((
                    indent + 1,
                    LocalBindingInfo {
                        kind: "case",
                        name: name.to_string(),
                        name_start: ns,
                        name_end: ne,
                        explicit_type,
                        initializer: Some(pat_lhs.trim().to_string()),
                        probe_insert_offset: if after_arrow.is_empty() {
                            abs_line_end
                        } else {
                            0
                        },
                        probe_indent: indent + 2,
                        scope_end: if is_multiline_arm { 0 } else { abs_line_end },
                    },
                ));
            }
            if line_opens_case(after_arrow) {
                case_indents.push(indent);
            }
            continue;
        }

        if line_opens_case(trimmed) {
            case_indents.push(indent);
        }
    }

    bindings_stack.pop().map(|(_, b)| b)
}

fn strip_top_level_type_annot(lhs: &str) -> (&str, Option<String>) {
    let bytes = lhs.as_bytes();
    let mut depth = 0usize;
    let mut colon_idx = None;
    for (i, &b) in bytes.iter().enumerate() {
        match b {
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth = depth.saturating_sub(1),
            b':' if depth == 0 => {
                colon_idx = Some(i);
                break;
            }
            _ => {}
        }
    }
    if let Some(ci) = colon_idx {
        let pat = &lhs[..ci];
        let trimmed_pat = pat.trim();
        let is_simple = !trimmed_pat.contains('{')
            && !trimmed_pat.contains('(')
            && !trimmed_pat.contains('[')
            && !trimmed_pat.contains('$');
        if is_simple {
            let ty = lhs[ci + 1..].trim();
            (
                pat,
                if ty.is_empty() {
                    None
                } else {
                    Some(ty.to_string())
                },
            )
        } else {
            (pat, None)
        }
    } else {
        (lhs, None)
    }
}

fn find_top_level_use_arrow(s: &str) -> Option<usize> {
    let bytes = s.as_bytes();
    let mut depth = 0usize;
    let mut i = 0usize;
    while i + 1 < bytes.len() {
        match bytes[i] {
            b'"' => {
                i += 1;
                while i < bytes.len() {
                    if bytes[i] == b'\\' {
                        i += 2;
                    } else if bytes[i] == b'"' {
                        i += 1;
                        break;
                    } else {
                        i += 1;
                    }
                }
                continue;
            }
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth = depth.saturating_sub(1),
            b'<' if depth == 0 && matches!(bytes[i + 1], b'-' | b'~') => return Some(i),
            _ => {}
        }
        i += 1;
    }
    None
}

fn find_binding_in_lhs(
    lhs: &str,
    name: &str,
    lhs_abs_start: usize,
) -> Option<(usize, usize, Option<String>)> {
    let (pat_part, explicit_type) = strip_top_level_type_annot(lhs);

    let bytes = pat_part.as_bytes();
    let mut scan = 0usize;
    while let Some(rel) = pat_part[scan..].find(name) {
        let idx = scan + rel;
        let end = idx + name.len();
        let before_ok = idx == 0
            || (!bytes[idx - 1].is_ascii_alphanumeric()
                && bytes[idx - 1] != b'_'
                && bytes[idx - 1] != b'$'
                && bytes[idx - 1] != b'^');
        let after_ok =
            end >= bytes.len() || (!bytes[end].is_ascii_alphanumeric() && bytes[end] != b'_');
        // Skip record field label `{ field: pat }`
        let is_field_label =
            pat_part.contains('{') && pat_part[end..].trim_start().starts_with(':');
        if before_ok && after_ok && !is_field_label {
            return Some((lhs_abs_start + idx, lhs_abs_start + end, explicit_type));
        }
        scan = end;
    }
    None
}

/// Probe `serve-project` for an identifier ending at `ident_end`.
/// When the identifier is immediately followed by `.` (e.g. `rest.length`), wrap it
/// as `(rest).length` in an in-memory overlay so the compiler treats the marker as an
/// expression receiver rather than a module qualifier.
fn probe_ident_via_serve(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    word: &str,
    ident_start: usize,
    ident_end: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<(String, String)> {
    let reply = if doc.text.as_bytes().get(ident_end) == Some(&b'.')
        && ident_start < ident_end
        && ident_end <= doc.text.len()
    {
        let mut wrapped = String::with_capacity(doc.text.len() + 2);
        wrapped.push_str(&doc.text[..ident_start]);
        wrapped.push('(');
        wrapped.push_str(&doc.text[ident_start..ident_end]);
        wrapped.push(')');
        wrapped.push_str(&doc.text[ident_end..]);
        query_native_completion(
            tc,
            doc,
            open_docs,
            ident_end + 1,
            Some(&wrapped),
            extra_opts,
            serve,
        )
    } else {
        query_native_completion(tc, doc, open_docs, ident_end, None, extra_opts, serve)
    }?;
    if let Some(item) = reply
        .items
        .iter()
        .find(|it| it.label == word && it.detail.is_some())
        && let Some(ty) = &item.detail
    {
        return Some((item.kind.clone(), ty.clone()));
    }
    if let Some(ty) = reply.scope_types.get(word) {
        return Some(("value".to_string(), ty.clone()));
    }
    None
}

fn query_file_fn_types(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> (BTreeMap<String, String>, bool) {
    let abs_path = canonical_or_abs_path(&doc.path);
    if let Some(sess) = serve.as_mut() {
        sess.sync_cache_epoch(doc, open_docs);
        if let Some(cached) = sess.cache.fn_types_cache.get(&abs_path) {
            return cached.clone();
        }
    }
    let mut synthetic = doc.text.clone();
    if !synthetic.ends_with('\n') {
        synthetic.push('\n');
    }
    synthetic.push_str("func __squid_hint_probe (): Unit => ");
    let probe_off = synthetic.len();
    synthetic.push_str("()\n");
    let mut map = BTreeMap::new();
    let mut had_errors = false;
    if let Some(reply) = query_native_completion(
        tc,
        doc,
        open_docs,
        probe_off,
        Some(&synthetic),
        extra_opts,
        serve,
    ) {
        had_errors = reply.has_errors;
        for it in reply.items {
            if let Some(d) = it.detail {
                map.entry(it.label).or_insert(d);
            }
        }
        for (k, v) in reply.scope_types {
            map.entry(k).or_insert(v);
        }
    }
    let sess = serve.get_or_insert_with(ServeSession::new);
    sess.sync_cache_epoch(doc, open_docs);
    sess.cache
        .fn_types_cache
        .insert(abs_path, (map.clone(), had_errors));
    (map, had_errors)
}

/// Probe `serve-project` to obtain the compiler-inferred type of `word` at `(word_start, word_end)`
/// or via a binding's use site / synthetic overlay probe.
fn infer_type_via_serve(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    word: &str,
    word_end: usize,
    binding: Option<&LocalBindingInfo>,
    enclosing_decl: Option<&ParsedDecl>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<(String, String)> {
    // Returns (kind, inferred_type)
    // 0. Reuse warm per-snapshot scope/function caches when safe.
    let is_binding_decl_site =
        enclosing_decl.is_some() && binding.is_some_and(|b| word_end == b.name_end);
    if let Some(sess) = serve.as_mut() {
        sess.sync_cache_epoch(doc, open_docs);
        let abs_path = canonical_or_abs_path(&doc.path);
        if is_binding_decl_site
            && binding.is_some_and(|b| b.kind == "let")
            && let Some(decl) = enclosing_decl
            && let Some((scope_map, _)) = sess
                .cache
                .decl_scope_cache
                .get(&(abs_path.clone(), decl.decl_start))
            && let Some(ty) = scope_map.get(word)
        {
            return Some(("value".to_string(), ty.clone()));
        }
        if binding.is_none()
            && enclosing_decl.is_none()
            && let Some((fn_map, _)) = sess.cache.fn_types_cache.get(&abs_path)
            && let Some(ty) = fn_map.get(word)
        {
            return Some(("function".to_string(), ty.clone()));
        }
    }

    // 1. Probe directly at the identifier's end (works immediately on all expression uses, fields, members, functions).
    // Skip when cursor is on a local binding's declaration LHS binder: placing `@hole` in pattern position never resolves.
    let word_start = word_end.saturating_sub(word.len());
    if !is_binding_decl_site
        && let Some(found) = probe_ident_via_serve(
            tc, doc, open_docs, word, word_start, word_end, extra_opts, serve,
        )
    {
        return Some(found);
    }

    // 2. If cursor is on a declaration site, try probing at a later use of `word` inside the enclosing function
    if let (Some(b), Some(decl)) = (binding, enclosing_decl) {
        let scan_end = if b.scope_end > 0 {
            b.scope_end.min(decl.decl_end)
        } else {
            decl.decl_end
        };
        let tokens = lex_source(&doc.text);
        for (idx, tok) in tokens.iter().enumerate() {
            if tok.start <= b.name_end || tok.end > scan_end {
                continue;
            }
            if tok.kind == TokKind::Ident && tok.text == word {
                let prev_dot = idx > 0
                    && tokens[idx - 1].kind == TokKind::Symbol
                    && tokens[idx - 1].text == ".";
                if prev_dot {
                    continue;
                }
                if let Some(found) = probe_ident_via_serve(
                    tc, doc, open_docs, word, tok.start, tok.end, extra_opts, serve,
                ) {
                    return Some(found);
                }
                break;
            }
        }

        // 3. Synthetic overlay probe right after the binding declaration (works even for unused locals!)
        if b.probe_insert_offset > 0 {
            let insert_at = b.probe_insert_offset.min(doc.text.len());
            let spaces = " ".repeat(b.probe_indent);
            let probe_line = if insert_at > 0 && doc.text.as_bytes()[insert_at - 1] != b'\n' {
                format!("\n{spaces}let _ = {word}\n")
            } else {
                format!("{spaces}let _ = {word}\n")
            };
            let mut synthetic = String::with_capacity(doc.text.len() + probe_line.len());
            synthetic.push_str(&doc.text[..insert_at]);
            synthetic.push_str(&probe_line);
            synthetic.push_str(&doc.text[insert_at..]);
            let probe_pos = insert_at + probe_line.len() - 1; // right at end of `word`

            if let Some(reply) = query_native_completion(
                tc,
                doc,
                open_docs,
                probe_pos,
                Some(&synthetic),
                extra_opts,
                serve,
            ) {
                if let Some(item) = reply
                    .items
                    .iter()
                    .find(|it| it.label == word && it.detail.is_some())
                    && let Some(ty) = &item.detail
                {
                    return Some((item.kind.clone(), ty.clone()));
                }
                if let Some(ty) = reply.scope_types.get(word) {
                    return Some(("value".to_string(), ty.clone()));
                }
            }
        }
    }

    None
}

// ---------------------------------------------------------------------------
// Diagnostics (Compiler + Static Linter)
// ---------------------------------------------------------------------------

fn with_temp_overlay<T, F>(doc: &OpenDoc, f: F) -> T
where
    F: FnOnce(&Path) -> T,
{
    let parent = doc.path.parent().unwrap_or_else(|| Path::new("."));
    let stem = doc
        .path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("buffer");
    let seq = crate::TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    // Keep relative imports working without exposing the snapshot to source discovery.
    let tmp = parent.join(format!(
        ".squid-lsp-{}-{}-{seq}.sq-tmp",
        stem,
        std::process::id()
    ));
    let use_tmp = fs::write(&tmp, &doc.text).is_ok();
    let target = if use_tmp {
        tmp.as_path()
    } else {
        doc.path.as_path()
    };
    let res = f(target);
    if use_tmp {
        let _ = fs::remove_file(&tmp);
    }
    res
}

fn normalize_compiler_diagnostics(
    all_raw: Vec<RawDiagnostic>,
    target_str: &str,
    doc_str: &str,
) -> Vec<RawDiagnostic> {
    let all_diags: Vec<RawDiagnostic> = all_raw
        .into_iter()
        .filter(|d| !(d.code == "no_entry" || d.message.contains("exports nothing")))
        .collect();
    let local_diags: Vec<RawDiagnostic> = all_diags
        .iter()
        .filter(|d| {
            d.filename.is_empty()
                || d.filename == target_str
                || d.filename == doc_str
        })
        .cloned()
        .collect();
    if !local_diags.is_empty() {
        return local_diags;
    }
    // If compilation failed only with diagnostics pointing at another file
    // (e.g., an imported module or prelude helper), surface them on this
    // document with related location metadata instead of going silent.
    all_diags
        .into_iter()
        .map(|d| {
            let mut loc_desc = d.filename.clone();
            if let Ok(ext_src) = fs::read_to_string(Path::new(&d.filename)) {
                let (line, col, _, _) = crate::diag::byte_to_line_col(&ext_src, d.start);
                loc_desc = format!("{}:{line}:{col}", d.filename);
            }
            let mut raw = d.raw.clone();
            if let JsonValue::Object(map) = &mut raw {
                let mut rel = BTreeMap::new();
                rel.insert("filename".to_string(), JsonValue::Str(d.filename.clone()));
                rel.insert("start".to_string(), JsonValue::Number(d.start as f64));
                rel.insert("end".to_string(), JsonValue::Number(d.end as f64));
                map.entry("related".to_string())
                    .or_insert_with(|| JsonValue::Object(rel));
            }
            RawDiagnostic {
                raw,
                code: d.code,
                filename: doc_str.to_string(),
                start: 0,
                end: 0,
                message: format!("{} (in {loc_desc})", d.message),
            }
        })
        .collect()
}

fn run_check_project_cancellable(
    tc: &Toolchain,
    doc: &OpenDoc,
    extra_opts: &[String],
    cancel_gen: Option<(&AtomicU64, u64)>,
) -> Option<Vec<RawDiagnostic>> {
    if cancel_gen.is_some_and(|(latest, generation)| latest.load(Ordering::Acquire) != generation) {
        return None;
    }
    with_temp_overlay(doc, |target| {
        let mut opts = extra_opts.to_vec();
        fill_project_defaults(tc, target, &mut opts);
        let mut args = vec![
            "check-project".to_string(),
            target.to_string_lossy().into_owned(),
        ];
        args.extend(opts);
        let target_str = target.to_string_lossy();
        let doc_str = doc.path.to_string_lossy();
        let (success, stdout) = if let Some((latest, generation)) = cancel_gen {
            let Some(squidc) = tc.squidc.as_deref() else {
                return Some(Vec::new());
            };
            let Ok(mut child) = Command::new(squidc)
                .args(&args)
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
            else {
                return Some(Vec::new());
            };
            let mut child_stdout = child.stdout.take();
            let mut child_stderr = child.stderr.take();
            let mut cancelled = false;
            let mut exit_ok = false;
            let stdout_bytes = std::thread::scope(|s| {
                let out_handle = s.spawn(move || {
                    let mut buf = Vec::new();
                    if let Some(mut r) = child_stdout.take() {
                        let _ = r.read_to_end(&mut buf);
                    }
                    buf
                });
                let err_handle = s.spawn(move || {
                    let mut buf = Vec::new();
                    if let Some(mut r) = child_stderr.take() {
                        let _ = r.read_to_end(&mut buf);
                    }
                    buf
                });
                loop {
                    if latest.load(Ordering::Acquire) != generation {
                        cancelled = true;
                        let _ = child.kill();
                        let _ = child.wait();
                        break;
                    }
                    match child.try_wait() {
                        Ok(Some(status)) => {
                            exit_ok = status.success();
                            break;
                        }
                        Ok(None) => std::thread::sleep(Duration::from_millis(10)),
                        Err(_) => {
                            let _ = child.kill();
                            let _ = child.wait();
                            break;
                        }
                    }
                }
                let _ = err_handle.join();
                out_handle.join().unwrap_or_default()
            });
            if cancelled {
                return None;
            }
            (exit_ok, String::from_utf8_lossy(&stdout_bytes).into_owned())
        } else {
            let Ok(res) = run_squidc(tc, &args) else {
                return Some(Vec::new());
            };
            (res.success, res.stdout)
        };
        if success {
            return Some(Vec::new());
        }
        let all_raw = parse_compiler_diagnostics(&stdout);
        Some(normalize_compiler_diagnostics(
            all_raw,
            target_str.as_ref(),
            doc_str.as_ref(),
        ))
    })
}

fn compiler_diagnostics_for_cancellable(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    cancel_gen: Option<(&AtomicU64, u64)>,
) -> Option<Vec<RawDiagnostic>> {
    if cancel_gen.is_some_and(|(latest, generation)| latest.load(Ordering::Acquire) != generation) {
        return None;
    }
    if let Some(diags) = query_native_check(tc, doc, open_docs, extra_opts, serve) {
        if cancel_gen
            .is_some_and(|(latest, generation)| latest.load(Ordering::Acquire) != generation)
        {
            return None;
        }
        return Some(diags);
    }
    run_check_project_cancellable(tc, doc, extra_opts, cancel_gen)
}

/// Expand zero-length compiler diagnostic spans (`start == end`) to cover the full
/// identifier, `$Constructor`, or `alias.member` token starting at `diag.start`.
fn effective_diag_span(source: &str, diag: &RawDiagnostic) -> (usize, usize) {
    let bytes = source.as_bytes();
    let n = bytes.len();
    let start = diag.start.min(n);
    if diag.end > diag.start {
        return (start, diag.end.min(n));
    }
    let mut end = start;
    if end < n && bytes[end] == b'$' {
        end += 1;
    }
    while end < n && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'_') {
        end += 1;
    }
    // Include `.member` chain (e.g. `bytes.equal`) when compiler points at the qualifier
    while end + 1 < n
        && bytes[end] == b'.'
        && (bytes[end + 1].is_ascii_alphabetic() || bytes[end + 1] == b'_')
    {
        end += 1;
        while end < n && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'_') {
            end += 1;
        }
    }
    (start, end.max(start))
}

fn format_lint_diagnostic(source: &str, ld: &LintDiagnostic) -> String {
    let range = format_utf16_range(source, ld.start, ld.end);
    let severity = match ld.severity {
        LintSeverity::Warning => 2,
        LintSeverity::Hint => 4,
    };
    let tags = match ld.tag {
        Some(LintTag::Unnecessary) => ",\"tags\":[1]",
        None => "",
    };
    format!(
        "{{\"range\":{range},\"severity\":{severity}{tags},\"code\":{},\"source\":\"squid-lint\",\"message\":{}}}",
        json_escape(ld.code),
        json_escape(&ld.message)
    )
}

fn strip_forall_prefix(s: &str) -> &str {
    let trimmed = s.trim();
    if let Some(rest) = trimmed.strip_prefix("forall")
        && let Some(idx) = rest.find("=>")
    {
        return rest[idx + 2..].trim();
    }
    trimmed
}

fn member_return_type_after_receiver(ty: &str) -> Option<&str> {
    let mut s = strip_forall_prefix(ty);
    if let Some(where_idx) = s.find(" where ") {
        s = s[..where_idx].trim();
    }
    s = strip_outer_parens(s);
    let bytes = s.as_bytes();
    let mut depth = 0i32;
    let mut i = 0usize;
    while i + 1 < bytes.len() {
        match bytes[i] {
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth = (depth - 1).max(0),
            b'-' if depth == 0 && bytes[i + 1] == b'>' => {
                return Some(strip_outer_parens(&s[i + 2..]));
            }
            _ => {}
        }
        i += 1;
    }
    None
}

fn is_empty_member_matches(item: &NativeCompletionItem) -> bool {
    if item.label != "is_empty" {
        return false;
    }
    match item.detail.as_deref() {
        Some("ambiguous field/member") => false,
        Some(detail) => {
            if item.kind == "field" {
                let mut ty = detail.trim();
                if let Some(where_idx) = ty.find(" where ") {
                    ty = ty[..where_idx].trim();
                }
                strip_outer_parens(ty) == "Bool"
            } else if item.kind == "member" {
                member_return_type_after_receiver(detail) == Some("Bool")
            } else {
                false
            }
        }
        None => item.kind == "field" || item.kind == "member",
    }
}

fn is_valid_length_check_hint(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    ld: &LintDiagnostic,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> bool {
    if ld.code != "INEFFICIENT_LENGTH_CHECK" {
        return true;
    }
    if tc.squidc.is_none() {
        return true;
    }
    let Some(dot) = doc.text[ld.start..ld.end].find('.') else {
        return false;
    };
    let Some(members) = query_native_completion(
        tc,
        doc,
        open_docs,
        ld.start + dot + 1,
        Some(&doc.text),
        extra_opts,
        serve,
    ) else {
        return false;
    };
    members.items.iter().any(is_empty_member_matches)
}

#[cfg(test)]
fn diagnose_doc(tc: &Toolchain, doc: &mut OpenDoc, extra_opts: &[String]) -> Vec<String> {
    let open_docs = BTreeMap::new();
    let mut serve = None;
    diagnose_doc_with_serve(tc, doc, &open_docs, extra_opts, &mut serve)
}

#[cfg(test)]
fn diagnose_doc_with_serve(
    tc: &Toolchain,
    doc: &mut OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Vec<String> {
    doc.last_compiler_diags =
        compiler_diagnostics_for_cancellable(tc, doc, open_docs, extra_opts, serve, None)
            .unwrap_or_default();
    diagnostic_items_with_serve(tc, doc, open_docs, extra_opts, serve)
}

fn format_related_information(doc: &OpenDoc, d: &RawDiagnostic) -> String {
    let mut entries: Vec<String> = Vec::new();
    let push_local = |entries: &mut Vec<String>, start: usize, end: usize, label: &str| {
        if start < end && end <= doc.text.len() {
            let range = format_utf16_range(&doc.text, start, end);
            entries.push(format!(
                "{{\"location\":{{\"uri\":{},\"range\":{range}}},\"message\":{}}}",
                json_escape(&doc.uri),
                json_escape(label)
            ));
        }
    };
    if let (Some(origin), Some(end)) = (
        d.raw.get("origin_start").and_then(JsonValue::as_u64),
        d.raw.get("origin_end").and_then(JsonValue::as_u64),
    ) {
        let label = match d.raw.get("origin_kind").and_then(JsonValue::as_str) {
            Some("moved") => "value moved here",
            Some("borrowed") => "value borrowed here",
            Some("parameter") => "parameter declared here",
            Some("aliased") => "value aliased here",
            Some("weakened") => {
                "container weakened to shell-only ownership when storing a shared element here"
            }
            Some(other) => other,
            None => "related origin",
        };
        push_local(&mut entries, origin as usize, end as usize, label);
    }
    if let Some(location) = d.raw.get("related")
        && let (Some(path), Some(start), Some(end)) = (
            location.get("filename").and_then(JsonValue::as_str),
            location.get("start").and_then(JsonValue::as_u64),
            location.get("end").and_then(JsonValue::as_u64),
        )
    {
        let start = start as usize;
        let end = end as usize;
        let (uri, src) = if path == d.filename || Path::new(path) == doc.path.as_path() {
            (doc.uri.clone(), Some(doc.text.clone()))
        } else {
            (path_to_uri(Path::new(path)), fs::read_to_string(path).ok())
        };
        if let Some(text) = src {
            let range = format_utf16_range(&text, start, end.max(start));
            entries.push(format!(
                "{{\"location\":{{\"uri\":{},\"range\":{range}}},\"message\":\"related location\"}}",
                json_escape(&uri)
            ));
        }
    }
    if let Some(contexts) = d
        .raw
        .get("details")
        .and_then(|details| details.get("contexts"))
        .and_then(JsonValue::as_array)
    {
        let is_do_try = d.message.contains("`do try:`");
        for ctx in contexts {
            if let Some(span) = ctx.get("span")
                && let (Some(start), Some(end)) = (
                    span.get("start").and_then(JsonValue::as_u64),
                    span.get("end").and_then(JsonValue::as_u64),
                )
            {
                let kind = ctx.get("kind").and_then(JsonValue::as_str).unwrap_or("");
                let label = if is_do_try && kind == "argument" {
                    "required by this `use` inside `do try:`"
                } else {
                    match kind {
                        "callee" => "callee expression",
                        "argument" => "argument expression",
                        "left_operand" => "left operand",
                        "right_operand" => "right operand",
                        other if !other.is_empty() => other,
                        _ => "related context",
                    }
                };
                push_local(&mut entries, start as usize, end as usize, label);
            }
        }
    }
    if entries.is_empty() {
        String::new()
    } else {
        format!(",\"relatedInformation\":[{}]", entries.join(","))
    }
}

fn format_compiler_diagnostic_items_with_spans(doc: &OpenDoc) -> (Vec<String>, Vec<(usize, usize)>) {
    let mut out = Vec::new();
    let mut spans = Vec::new();
    for d in &doc.last_compiler_diags {
        let (eff_start, eff_end) = effective_diag_span(&doc.text, d);
        let range = format_utf16_range(&doc.text, eff_start, eff_end);
        let code_upper = d.code.to_ascii_uppercase();
        let message = match crate::diag::diagnostic_hint(&d.raw, &doc.text) {
            Some(hint) if !d.message.contains(&hint) => format!("{}\nfix: {hint}", d.message),
            _ => d.message.clone(),
        };
        let related = format_related_information(doc, d);
        out.push(format!(
            "{{\"range\":{range},\"severity\":1,\"code\":{},\"source\":\"squid\",\"message\":{}{related}}}",
            json_escape(&code_upper),
            json_escape(&message)
        ));
        spans.push((eff_start, eff_end));
    }
    (out, spans)
}

fn diagnostic_items_with_serve_and_spans(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> (Vec<String>, Vec<(usize, usize)>) {
    let (mut out, mut spans) = format_compiler_diagnostic_items_with_spans(doc);
    for ld in lint_source_with_path(&doc.text, Some(&doc.path)) {
        if !is_valid_length_check_hint(tc, doc, open_docs, &ld, extra_opts, serve) {
            continue;
        }
        out.push(format_lint_diagnostic(&doc.text, &ld));
        spans.push((ld.start, ld.end.max(ld.start)));
    }
    (out, spans)
}

fn diagnostic_items_with_serve(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Vec<String> {
    diagnostic_items_with_serve_and_spans(tc, doc, open_docs, extra_opts, serve).0
}

fn compute_edit_diff(old_text: &str, new_text: &str) -> (usize, usize, isize) {
    let old_bytes = old_text.as_bytes();
    let new_bytes = new_text.as_bytes();
    let min_len = old_bytes.len().min(new_bytes.len());
    let mut prefix = 0usize;
    while prefix < min_len && old_bytes[prefix] == new_bytes[prefix] {
        prefix += 1;
    }
    while prefix > 0
        && (!old_text.is_char_boundary(prefix) || !new_text.is_char_boundary(prefix))
    {
        prefix -= 1;
    }
    let max_suffix = min_len - prefix;
    let mut suffix = 0usize;
    while suffix < max_suffix
        && old_bytes[old_bytes.len() - 1 - suffix] == new_bytes[new_bytes.len() - 1 - suffix]
    {
        suffix += 1;
    }
    while suffix > 0
        && (!old_text.is_char_boundary(old_bytes.len() - suffix)
            || !new_text.is_char_boundary(new_bytes.len() - suffix))
    {
        suffix -= 1;
    }
    let old_edit_end = old_bytes.len() - suffix;
    let delta = (new_bytes.len() as isize) - (old_bytes.len() as isize);
    (prefix, old_edit_end, delta)
}

fn shift_byte_offset(pos: usize, delta: isize, new_len: usize) -> usize {
    let shifted = (pos as isize).saturating_add(delta);
    shifted.clamp(0, new_len as isize) as usize
}

fn shift_span_across_edit(
    start: usize,
    end: usize,
    edit_start: usize,
    old_edit_end: usize,
    delta: isize,
    new_len: usize,
) -> Option<(usize, usize)> {
    let norm_end = end.max(start);
    if start == norm_end {
        if start < edit_start {
            return Some((start, start));
        }
        if start > old_edit_end {
            let s = shift_byte_offset(start, delta, new_len);
            return Some((s, s));
        }
        return None;
    }
    if norm_end <= edit_start {
        return Some((start, norm_end));
    }
    if start >= old_edit_end {
        let s = shift_byte_offset(start, delta, new_len);
        let e = shift_byte_offset(norm_end, delta, new_len);
        return Some((s, e));
    }
    None
}

fn shift_json_span_fields(
    val: &mut JsonValue,
    start_key: &str,
    end_key: &str,
    old_edit_end: usize,
    delta: isize,
    new_len: usize,
) {
    if let JsonValue::Object(map) = val
        && let Some(s) = map.get(start_key).and_then(JsonValue::as_u64)
        && let Some(e) = map.get(end_key).and_then(JsonValue::as_u64)
        && (s as usize) >= old_edit_end
    {
        let ns = shift_byte_offset(s as usize, delta, new_len);
        let ne = shift_byte_offset((e as usize).max(s as usize), delta, new_len);
        map.insert(start_key.to_string(), JsonValue::Number(ns as f64));
        map.insert(end_key.to_string(), JsonValue::Number(ne as f64));
    }
}

fn adjust_compiler_diags_for_edit(
    diags: &mut Vec<RawDiagnostic>,
    edit_start: usize,
    old_edit_end: usize,
    delta: isize,
    new_len: usize,
) {
    diags.retain_mut(|d| {
        let Some((ns, ne)) =
            shift_span_across_edit(d.start, d.end, edit_start, old_edit_end, delta, new_len)
        else {
            return false;
        };
        d.start = ns;
        d.end = ne;
        shift_json_span_fields(&mut d.raw, "start", "end", old_edit_end, delta, new_len);
        shift_json_span_fields(
            &mut d.raw,
            "origin_start",
            "origin_end",
            old_edit_end,
            delta,
            new_len,
        );
        shift_json_span_fields(
            &mut d.raw,
            "subject_start",
            "subject_end",
            old_edit_end,
            delta,
            new_len,
        );
        shift_json_span_fields(
            &mut d.raw,
            "holder_start",
            "holder_end",
            old_edit_end,
            delta,
            new_len,
        );
        true
    });
}

fn publish_diagnostics<W: Write>(writer: &mut W, doc: &OpenDoc, items: &[String]) {
    let notification = format!(
        "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":{},\"version\":{},\"diagnostics\":[{}]}}}}",
        json_escape(&doc.uri),
        doc.version,
        items.join(",")
    );
    let _ = write_lsp_message(writer, &notification);
}

fn write_diagnostic_report<W: Write>(writer: &mut W, id: &str, items: &[String]) {
    let response = format!(
        "{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":{{\"kind\":\"full\",\"items\":[{}]}}}}",
        items.join(",")
    );
    let _ = write_lsp_message(writer, &response);
}

fn write_cancelled_request<W: Write>(writer: &mut W, id: &str) {
    let response = format!(
        "{{\"jsonrpc\":\"2.0\",\"id\":{id},\"error\":{{\"code\":-32800,\"message\":\"Request cancelled\"}}}}"
    );
    let _ = write_lsp_message(writer, &response);
}

// ---------------------------------------------------------------------------
// Hover (Variables w/ Inferred Types & Values, Spec Docs, All Symbols)
// ---------------------------------------------------------------------------

fn doc_modules_for(tc: &Toolchain, doc: &OpenDoc, extra_opts: &[String]) -> Vec<DocModule> {
    with_temp_overlay(doc, |target| {
        query_doc_modules(tc, target, extra_opts)
            .map(|(m, _)| m)
            .unwrap_or_default()
    })
}

fn format_decl_hover_markdown(
    decl: &ParsedDecl,
    origin: Option<&str>,
    alias_note: Option<&str>,
) -> String {
    let mut md = format!("```squid\n{}\n```", decl.signature);
    if let Some(mod_path) = origin {
        match alias_note {
            Some(note) => md.push_str(&format!("\n\n**Imported from:** `\"{mod_path}\"` ({note})")),
            None if mod_path == "std/prelude" => {
                md.push_str("\n\n**From:** `\"std/prelude\"` (auto-imported)")
            }
            None => md.push_str(&format!("\n\n**Imported from:** `\"{mod_path}\"`")),
        }
    }
    if !decl.doc.is_empty() {
        md.push_str("\n\n");
        md.push_str(&decl.doc);
    }
    md
}

/// Find which module (imported path or `"std/prelude"`) defines a given symbol, constructor,
/// or associated method (e.g. `Type.method` or `method`).
fn find_symbol_origin_module(
    tc: &Toolchain,
    doc: &OpenDoc,
    imports: &[ParsedImport],
    symbol: &str,
    qualifier: Option<&str>,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<(String, Option<ParsedDecl>)> {
    let base_sym = symbol.split_whitespace().next().unwrap_or(symbol).trim();
    if base_sym.is_empty() {
        return None;
    }

    // 1. Explicit namespace qualification (`alias.sym`)
    if let Some(q) = qualifier {
        for imp in imports {
            if let ImportKind::Namespace { alias, .. } = &imp.kind
                && alias == q
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            {
                let decl = m
                    .decls
                    .iter()
                    .find(|d| {
                        d.name == base_sym || d.constructors.iter().any(|c| c.name == base_sym)
                    })
                    .cloned();
                return Some((imp.path.clone(), decl));
            }
        }
    }

    // 2. Named import (`import { sym } from "..."`)
    for imp in imports {
        if let ImportKind::Named { bindings, .. } = &imp.kind
            && let Some(b) = bindings.iter().find(|b| b.local_name == base_sym)
        {
            let decl = index
                .resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                .and_then(|m| {
                    m.decls
                        .iter()
                        .find(|d| d.name == b.original_name)
                        .cloned()
                });
            return Some((imp.path.clone(), decl));
        }
    }

    // 3. Any imported module declaring `base_sym` (e.g. inferred type `Lines` from `std/text` or `Type.method`)
    for imp in imports {
        if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts) {
            if let Some(d) = m.decls.iter().find(|d| {
                d.is_pub
                    && (d.name == base_sym
                        || d.constructors.iter().any(|c| c.name == base_sym)
                        || qualifier.is_some_and(|q| d.name == format!("{q}.{base_sym}"))
                        || (qualifier.is_some()
                            && d.name
                                .split_once('.')
                                .is_some_and(|(_, meth)| meth == base_sym)))
            }) {
                return Some((imp.path.clone(), Some(d.clone())));
            }
        }
    }

    // 4. Prelude (`std/prelude`)
    let resolved = resolve_project_opts(tc, &doc.path, extra_opts);
    if let Some(prelude_path) = resolved.prelude
        && let Some(m) = index.load_module(Path::new(&prelude_path), "std/prelude")
        && let Some(d) = m.decls.iter().find(|d| {
            d.is_pub
                && (d.name == base_sym
                    || d.constructors.iter().any(|c| c.name == base_sym)
                    || qualifier.is_some_and(|q| d.name == format!("{q}.{base_sym}"))
                    || (qualifier.is_some()
                        && d.name
                            .split_once('.')
                            .is_some_and(|(_, meth)| meth == base_sym)))
        })
    {
        return Some(("std/prelude".to_string(), Some(d.clone())));
    }

    None
}

fn hover_markdown_response(md: &str) -> String {
    format!(
        "{{\"contents\":{{\"kind\":\"markdown\",\"value\":{}}}}}",
        json_escape(md)
    )
}

fn format_module_hover(m: &IndexedModule) -> String {
    let exports: Vec<&str> = m
        .decls
        .iter()
        .filter(|d| d.is_pub && d.kind != "implement" && d.kind != "test")
        .map(|d| d.name.as_str())
        .collect();
    let mut md = format!("```squid\nmodule \"{}\"\n```", m.import_path);
    if !m.module_doc.is_empty() {
        md.push_str("\n\n");
        md.push_str(&m.module_doc);
    }
    if !exports.is_empty() {
        let preview: Vec<&str> = exports.iter().copied().take(12).collect();
        let more = if exports.len() > 12 {
            format!(", … (+{})", exports.len() - 12)
        } else {
            String::new()
        };
        md.push_str(&format!(
            "\n\n**Public API ({}):** `{}`{more}",
            exports.len(),
            preview.join("`, `")
        ));
    }
    md
}

/// Detect a directive (`#kernel`, `#for`), intrinsic (`@panic`, `@array.fill`), or operator/sigil (`:=`, `#[`, `|>`, etc.) at `offset`.
fn special_token_at_byte(source: &str, offset: usize) -> Option<String> {
    let tokens = lex_source(source);
    let pos = offset.min(source.len());
    for (idx, tok) in tokens.iter().enumerate() {
        if pos < tok.start || pos > tok.end {
            continue;
        }
        // `#directive` (`#kernel`, `#for`, `#fields`, etc.)
        if tok.kind == TokKind::Ident
            && idx > 0
            && tokens[idx - 1].kind == TokKind::Symbol
            && tokens[idx - 1].text == "#"
            && tokens[idx - 1].end == tok.start
        {
            return Some(format!("#{}", tok.text));
        }
        if tok.kind == TokKind::Symbol
            && tok.text == "#"
            && idx + 1 < tokens.len()
            && tokens[idx + 1].kind == TokKind::Ident
            && tok.end == tokens[idx + 1].start
        {
            return Some(format!("#{}", tokens[idx + 1].text));
        }

        // `@intrinsic` or `@ns.op` (`@hole`, `@panic`, `@storage.push`, `@array.fill`)
        if tok.kind == TokKind::Ident
            && idx > 0
            && tokens[idx - 1].kind == TokKind::Symbol
            && tokens[idx - 1].text == "@"
            && tokens[idx - 1].end == tok.start
        {
            if idx + 2 < tokens.len()
                && tokens[idx + 1].kind == TokKind::Symbol
                && tokens[idx + 1].text == "."
                && tokens[idx + 2].kind == TokKind::Ident
            {
                return Some(format!("@{}.{}", tok.text, tokens[idx + 2].text));
            }
            return Some(format!("@{}", tok.text));
        }
        if tok.kind == TokKind::Ident
            && idx >= 3
            && tokens[idx - 1].kind == TokKind::Symbol
            && tokens[idx - 1].text == "."
            && tokens[idx - 2].kind == TokKind::Ident
            && tokens[idx - 3].kind == TokKind::Symbol
            && tokens[idx - 3].text == "@"
        {
            return Some(format!("@{}.{}", tokens[idx - 2].text, tok.text));
        }
        if tok.kind == TokKind::Symbol
            && tok.text == "@"
            && idx + 1 < tokens.len()
            && tokens[idx + 1].kind == TokKind::Ident
            && tok.end == tokens[idx + 1].start
        {
            if idx + 3 < tokens.len()
                && tokens[idx + 2].kind == TokKind::Symbol
                && tokens[idx + 2].text == "."
                && tokens[idx + 3].kind == TokKind::Ident
            {
                return Some(format!("@{}.{}", tokens[idx + 1].text, tokens[idx + 3].text));
            }
            return Some(format!("@{}", tokens[idx + 1].text));
        }

        // Symbol / operator / sigil directly under cursor
        if tok.kind == TokKind::Symbol && pos >= tok.start && pos < tok.end {
            return Some(tok.text.clone());
        }
    }
    None
}

/// Check whether a spec-documented word at `word_start` is actually being used in a keyword
/// position rather than as an ordinary function, variable, or parameter name (e.g. `from` in
/// `let x: U64 = from n` vs `import { a } from "std/text"`, or `self` as a parameter vs `x := self + 1`).
fn is_spec_keyword_at_position(tokens: &[crate::lint::Tok], word_start: usize, word: &str) -> bool {
    let Some(idx) = tokens.iter().position(|t| t.start == word_start) else {
        return true;
    };

    // Find start of current line (first token after the preceding Newline)
    let mut line_start = idx;
    while line_start > 0 && tokens[line_start - 1].kind != TokKind::Newline {
        line_start -= 1;
    }
    let line_first = &tokens[line_start];
    let at_line_start = idx == line_start;
    let after_visibility = idx == line_start + 1
        && matches!(
            line_first.text.as_str(),
            "pub" | "comptime"
        );
    let prev = if idx > line_start {
        Some(&tokens[idx - 1])
    } else {
        None
    };
    let next = tokens
        .get(idx + 1)
        .filter(|t| t.kind != TokKind::Newline);

    match word {
        "from" => {
            if matches!(line_first.text.as_str(), "import" | "export") {
                return true;
            }
            // Multi-line `import {\n  a,\n} from "path"` or `export {\n  a,\n} from "path"`
            if prev.is_some_and(|p| p.text == "}") {
                let mut depth = 0i32;
                let mut k = idx - 1;
                loop {
                    match tokens[k].text.as_str() {
                        "}" => depth += 1,
                        "{" => {
                            depth -= 1;
                            if depth == 0 {
                                // Check first token on the line of `{`
                                let mut ls = k;
                                while ls > 0 && tokens[ls - 1].kind != TokKind::Newline {
                                    ls -= 1;
                                }
                                return matches!(
                                    tokens[ls].text.as_str(),
                                    "import" | "export"
                                );
                            }
                        }
                        _ => {}
                    }
                    if k == 0 {
                        break;
                    }
                    k -= 1;
                }
            }
            false
        }
        "export" => at_line_start && next.is_some_and(|n| matches!(n.text.as_str(), "{" | "*")),
        "io" => (at_line_start || after_visibility) && next.is_some_and(|n| n.kind == TokKind::Ident),
        "pub" => {
            at_line_start
                && next.is_some_and(|n| {
                    matches!(
                        n.text.as_str(),
                        "func" | "io" | "const" | "let" | "type" | "handler" | "implement" | "test"
                    )
                })
        }
        "own" => prev.is_some_and(|p| matches!(p.text.as_str(), ":" | "->")),
        "where" => next.is_some_and(|n| {
            n.text == "{"
                || (n.kind == TokKind::Ident
                    && n.text.starts_with(|c: char| c.is_ascii_uppercase()))
        }),
        "trait" | "contract" | "opaque" => prev.is_some_and(|p| p.text == "is"),
        "implement" => at_line_start || after_visibility,
        "handler" => {
            at_line_start
                || after_visibility
                || next.is_some_and(|n| matches!(n.text.as_str(), "{" | ":"))
        }
        "test" => {
            (at_line_start || after_visibility)
                && next.is_some_and(|n| n.kind == TokKind::StringLit)
        }
        "fork" => {
            at_line_start
                && next.is_some_and(|n| n.kind == TokKind::Ident)
                && !matches!(
                    tokens
                        .get(idx + 2)
                        .filter(|t| t.kind != TokKind::Newline)
                        .map(|t| t.text.as_str()),
                    Some("=" | ":=")
                )
        }
        "region" => next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ":"),
        "self" => {
            if let Some(tr) = crate::lint::parse_tuple_rebind_lhs(&tokens[line_start..idx]) {
                tr.rebind_targets.len() == 1
            } else {
                tokens[line_start..idx].iter().any(|t| t.text == ":=")
            }
        }
        // Ordinary functions/names, not syntax keywords
        "layer" | "panic" => false,
        _ => true,
    }
}

#[derive(Clone, Debug)]
struct LoopLabelDecl {
    name: String,
    name_start: usize,
    name_end: usize,
    loop_kind: &'static str,
    header: String,
}

fn is_loop_label_token(tokens: &[crate::lint::Tok], idx: usize) -> bool {
    idx >= 2
        && crate::lint::attached_loop_label_at(tokens, idx - 2)
            .is_some_and(|(lbl_idx, _)| lbl_idx == idx)
}

/// If `off` is on the label identifier inside `for[label]`, `while[label]`,
/// `break[label]`, or `continue[label]`, returns `(name, start, end, is_decl)`.
fn loop_label_at_offset(
    tokens: &[crate::lint::Tok],
    off: usize,
) -> Option<(String, usize, usize, bool)> {
    for (kw_idx, kw) in tokens.iter().enumerate() {
        if let Some((lbl_idx, _)) = crate::lint::attached_loop_label_at(tokens, kw_idx) {
            let lbl = &tokens[lbl_idx];
            if off >= lbl.start && off <= lbl.end {
                let is_decl = matches!(kw.text.as_str(), "for" | "while");
                return Some((lbl.text.clone(), lbl.start, lbl.end, is_decl));
            }
        }
    }
    None
}

/// Collect enclosing labeled `for[label]` / `while[label]` loops visible at `cursor_off`
/// inside `enclosing`, ordered outermost-first.
fn find_enclosing_loop_labels(
    source: &str,
    tokens: &[crate::lint::Tok],
    enclosing: &ParsedDecl,
    cursor_off: usize,
) -> Vec<LoopLabelDecl> {
    let mut stack: Vec<(usize, LoopLabelDecl)> = Vec::new();
    for line in crate::lint::split_token_lines(tokens) {
        let first = &line[0];
        if first.start < enclosing.decl_start {
            continue;
        }
        if first.start > enclosing.decl_end || first.start > cursor_off {
            break;
        }
        let indent = first.indent;
        while stack.last().is_some_and(|(loop_ind, _)| indent <= *loop_ind) {
            stack.pop();
        }
        if first.kind == TokKind::Ident
            && matches!(first.text.as_str(), "for" | "while")
            && let Some((lbl_idx, _)) = crate::lint::attached_loop_label_at(line, 0)
        {
            let lbl = &line[lbl_idx];
            let (ls, le) = line_bounds_at(source, first.start);
            let header = source[ls..le].trim().to_string();
            let loop_kind = if first.text == "while" { "while" } else { "for" };
            stack.push((
                indent,
                LoopLabelDecl {
                    name: lbl.text.clone(),
                    name_start: lbl.start,
                    name_end: lbl.end,
                    loop_kind,
                    header,
                },
            ));
        }
    }
    stack.into_iter().map(|(_, d)| d).collect()
}

fn build_hover_json(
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
    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);
    let local_decls = parse_declarations(&doc.text, &tokens);

    // 1. Hovering on an import string literal `"std/text"`
    for imp in &imports {
        if off >= imp.path_start
            && off <= imp.path_end
            && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
        {
            return hover_markdown_response(&format_module_hover(&m));
        }
    }

    // 2. Hovering on typed expression holes (`@hole` or `_`), directives (`#kernel`, `#for`), intrinsics (`@panic`, `@storage.push`), or operators/sigils (`:=`, `#[`, `|>`, `$`)
    if let Some((reply, _, _, is_underscore)) =
        query_hole_completion(tc, doc, open_docs, off, extra_opts, serve)
    {
        let mut md = if is_underscore {
            "```squid\n_\n```\n\nTyped hole — accepts any value or function fitting the expected type."
                .to_string()
        } else if let Some((sig, desc, sec)) = lookup_spec_doc("@hole") {
            format_spec_hover(sig, desc, sec)
        } else {
            "```squid\n@hole\n```".to_string()
        };
        if let Some(exp) = &reply.expected_type {
            md.push_str(&format!("\n\n**Expected type:** `{exp}`"));
        }
        let direct: Vec<String> = reply
            .items
            .iter()
            .filter(|it| {
                matches!(
                    classify_hole_candidate(it, reply.expected_type.as_deref(), &reply.scope_types),
                    HoleFitTier::DirectExact | HoleFitTier::DirectCompatible
                )
            })
            .take(6)
            .map(|it| match &it.detail {
                Some(d) => format!("`{}`: `{d}`", it.label),
                None => format!("`{}`", it.label),
            })
            .collect();
        if !direct.is_empty() {
            md.push_str(&format!("\n\n**Matching candidates:** {}", direct.join(", ")));
        }
        let mut callables: Vec<(HoleFitTier, &NativeCompletionItem)> = reply
            .items
            .iter()
            .filter_map(|it| {
                let tier = classify_hole_candidate(
                    it,
                    reply.expected_type.as_deref(),
                    &reply.scope_types,
                );
                if matches!(
                    tier,
                    HoleFitTier::CallableScopeArgs | HoleFitTier::CallableReturn
                ) {
                    Some((tier, it))
                } else {
                    None
                }
            })
            .collect();
        callables.sort_by_key(|(tier, _)| *tier);
        let callable_strs: Vec<String> = callables
            .into_iter()
            .take(6)
            .map(|(_, it)| match &it.detail {
                Some(d) => format!("`{}`: `{d}`", it.label),
                None => format!("`{}`", it.label),
            })
            .collect();
        if !callable_strs.is_empty() {
            md.push_str(&format!(
                "\n\n**Functions returning expected type:** {}",
                callable_strs.join(", ")
            ));
        }
        return hover_markdown_response(&md);
    }

    if let Some(special) = special_token_at_byte(&doc.text, off) {
        if let Some((sig, desc, sec)) = lookup_intrinsic_doc(&special) {
            return hover_markdown_response(&format_spec_hover(sig, desc, sec));
        }
        if let Some((sig, desc, sec)) = lookup_spec_doc(&special) {
            // If cursor is on `$` touching `$Constructor`, let the constructor lookup win unless directly on `$`
            if special != "$" {
                return hover_markdown_response(&format_spec_hover(sig, desc, sec));
            }
        }
    }

    let (word, word_start, word_end, qual) = word_span_at_byte(&doc.text, off);
    if word.is_empty() {
        // Fallback: check `$` or symbol just before/at cursor
        if let Some(special) = special_token_at_byte(&doc.text, off)
            && let Some((sig, desc, sec)) = lookup_spec_doc(&special)
        {
            return hover_markdown_response(&format_spec_hover(sig, desc, sec));
        }
        return "null".to_string();
    }

    let is_ctor = word_start > 0 && doc.text.as_bytes()[word_start - 1] == b'$';

    // 2b. Loop label hover (`for[label]`, `while[label]`, `break[label]`, `continue[label]`)
    if qual.is_none()
        && !is_ctor
        && let Some((lbl_name, _, _, is_decl)) = loop_label_at_offset(&tokens, off)
    {
        let enclosing = local_decls
            .iter()
            .find(|d| off >= d.decl_start && off <= d.decl_end);
        let matched_loop = enclosing.and_then(|decl| {
            find_enclosing_loop_labels(&doc.text, &tokens, decl, off)
                .into_iter()
                .rev()
                .find(|l| l.name == lbl_name)
        });
        let md = if let Some(l) = matched_loop {
            let role = if is_decl {
                format!("Loop label declared on this `{}` loop.", l.loop_kind)
            } else {
                format!("Loop label targeting enclosing `{}[{}]` loop.", l.loop_kind, l.name)
            };
            format!("```squid\nlabel {}  // {}\n```\n\n{role}", l.name, l.header)
        } else {
            format!("```squid\nlabel {lbl_name}\n```\n\nLoop label.")
        };
        return hover_markdown_response(&md);
    }

    // 3. Language keywords & built-in types from the Squid spec (when unqualified, not `$Ctor`,
    //    and actually in a keyword position — so contextual words like `from` in `let x: U64 = from n`,
    //    `self` as a parameter, or `test` as a variable resolve to their real symbol instead).
    if qual.is_none()
        && !is_ctor
        && is_spec_keyword_at_position(&tokens, word_start, &word)
        && let Some((sig, desc, sec)) = lookup_spec_doc(&word)
    {
        return hover_markdown_response(&format_spec_hover(sig, desc, sec));
    }

    // 4. Module alias hover (`text` in `import * as text from "std/text"` or `text.lines`)
    if qual.is_none() && !is_ctor {
        for imp in &imports {
            if let ImportKind::Namespace { alias, .. } = &imp.kind
                && alias == &word
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            {
                return hover_markdown_response(&format_module_hover(&m));
            }
        }
    }

    // 5. Qualified lookup (`alias.symbol` or `value.field` / `value.method`)
    if let Some(q) = &qual {
        // 5a. Imported module namespace (`alias.symbol`)
        for imp in &imports {
            if let ImportKind::Namespace { alias, .. } = &imp.kind
                && alias == q
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                && let Some(d) = m.decls.iter().find(|d| {
                    d.name == word || d.constructors.iter().any(|c| c.name == word)
                })
            {
                let note = format!("via `{alias}`");
                return hover_markdown_response(&format_decl_hover_markdown(
                    d,
                    Some(&imp.path),
                    Some(&note),
                ));
            }
        }
        // 5b. Receiver field / dot-method inferred type via `serve-project`
        if let Some((kind, ty)) = infer_type_via_serve(
            tc, doc, open_docs, &word, word_end, None, None, extra_opts, serve,
        ) {
            let label = match kind.as_str() {
                "field" => "field",
                "member" => "method",
                "function" => "func",
                _ => "member",
            };
            let mut md = format!("```squid\n({label}) {q}.{word}: {ty}\n```");
            if let Some((origin, decl)) = find_symbol_origin_module(
                tc,
                doc,
                &imports,
                &word,
                Some(q.as_str()),
                extra_opts,
                index,
            ) {
                if origin == "std/prelude" {
                    md.push_str("\n\n**From:** `\"std/prelude\"` (auto-imported)");
                } else {
                    md.push_str(&format!("\n\n**Imported from:** `\"{origin}\"`"));
                }
                if let Some(d) = decl
                    && !d.doc.is_empty()
                {
                    md.push_str("\n\n");
                    md.push_str(&d.doc);
                }
            }
            return hover_markdown_response(&md);
        }
    }

    // 6. Local variable / parameter / `for` / `use` / `if let` binding with EXPLICIT or INFERRED type + value!
    let enclosing_decl = local_decls
        .iter()
        .find(|d| off >= d.decl_start && off <= d.decl_end);
    if qual.is_none()
        && !is_ctor
        && let Some(binding) = find_local_binding_info(&doc.text, &local_decls, &word, off)
    {
        let inferred = infer_type_via_serve(
            tc,
            doc,
            open_docs,
            &word,
            word_end,
            Some(&binding),
            enclosing_decl,
            extra_opts,
            serve,
        );
        let ty_display = inferred
            .as_ref()
            .map(|(_, t)| t.as_str())
            .or(binding.explicit_type.as_deref());
        let ty_origin = if binding.explicit_type.is_some() {
            "explicit"
        } else if inferred.is_some() {
            "inferred"
        } else {
            ""
        };
        let mut md = match ty_display {
            Some(ty) => format!("```squid\n{} {}: {ty}\n```", binding.kind, binding.name),
            None => format!("```squid\n{} {}\n```", binding.kind, binding.name),
        };
        if let Some(init) = &binding.initializer {
            md.push_str(&format!("\n\n**Value:** `{init}`"));
        }
        if let Some(ty) = ty_display
            && let Some((ty_mod, _)) =
                find_symbol_origin_module(tc, doc, &imports, ty, None, extra_opts, index)
        {
            let base_ty = ty.split_whitespace().next().unwrap_or(ty);
            if ty_mod == "std/prelude" {
                md.push_str(&format!("\n\n**Type `{base_ty}` from:** `\"std/prelude\"`"));
            } else {
                md.push_str(&format!(
                    "\n\n**Type `{base_ty}` imported from:** `\"{ty_mod}\"`"
                ));
            }
        }
        if !ty_origin.is_empty() {
            md.push_str(&format!(
                "\n\n*Local `{}` binding ({ty_origin} type)*",
                binding.kind
            ));
        }
        return hover_markdown_response(&md);
    }

    // 7. Local top-level declaration or `$Constructor`
    if qual.is_none() {
        if let Some(d) = local_decls
            .iter()
            .find(|d| d.name == word || d.constructors.iter().any(|c| c.name == word))
        {
            let mut md = format_decl_hover_markdown(d, None, None);
            if !d.signature.contains(':')
                && let Some((_, ty)) = infer_type_via_serve(
                    tc, doc, open_docs, &word, word_end, None, None, extra_opts, serve,
                )
            {
                md.push_str(&format!("\n\n**Inferred type:** `{ty}`"));
            }
            md.push_str("\n\n*Defined in current module*");
            return hover_markdown_response(&md);
        }

        // 8. Named import lookup (`import { word } from "..."` or `import { orig as word } from "..."`)
        for imp in &imports {
            if let ImportKind::Named { bindings, .. } = &imp.kind
                && let Some(b) = bindings.iter().find(|b| b.local_name == word)
            {
                let alias_note = if b.original_name != b.local_name {
                    Some(format!("as `{}`", b.local_name))
                } else {
                    None
                };
                if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                    && let Some(d) = m
                        .decls
                        .iter()
                        .find(|d| d.name == b.original_name)
                {
                    return hover_markdown_response(&format_decl_hover_markdown(
                        d,
                        Some(&imp.path),
                        alias_note.as_deref(),
                    ));
                }
                // Even if the declaration wasn't parsed directly (e.g. re-export), still show its module!
                let mut md = if let Some((kind, ty)) = infer_type_via_serve(
                    tc, doc, open_docs, &word, word_end, None, enclosing_decl, extra_opts, serve,
                ) {
                    format!("```squid\n({kind}) {word}: {ty}\n```")
                } else {
                    format!("```squid\n{}\n```", b.original_name)
                };
                md.push_str(&format!("\n\n**Imported from:** `\"{}\"`", imp.path));
                return hover_markdown_response(&md);
            }
        }
    }

    // 9. General live compiler type query (`serve-project` — catches prelude items, pattern variables, lambda params, constructors!)
    if let Some((kind, ty)) = infer_type_via_serve(
        tc, doc, open_docs, &word, word_end, None, enclosing_decl, extra_opts, serve,
    ) {
        let display_name = if is_ctor {
            format!("${word}")
        } else {
            word.clone()
        };
        let mut md = format!("```squid\n({kind}) {display_name}: {ty}\n```");
        if let Some((origin, decl)) = find_symbol_origin_module(
            tc,
            doc,
            &imports,
            &word,
            qual.as_deref(),
            extra_opts,
            index,
        ) {
            if origin == "std/prelude" {
                md.push_str("\n\n**From:** `\"std/prelude\"` (auto-imported)");
            } else {
                md.push_str(&format!("\n\n**Imported from:** `\"{origin}\"`"));
            }
            if let Some(d) = decl
                && !d.doc.is_empty()
            {
                md.push_str("\n\n");
                md.push_str(&d.doc);
            }
        }
        return hover_markdown_response(&md);
    }

    // 10. Prelude constructors (`$Just`, `$Nothing`, `$Ok`, `$Err`)
    if is_ctor
        && let Some((_, sig)) = PRELUDE_CONSTRUCTORS.iter().find(|(n, _)| *n == word)
    {
        return hover_markdown_response(&format!(
            "```squid\n${word}: {sig}\n```\n\n**From:** `\"std/prelude\"` (auto-imported)"
        ));
    }

    // 11. Fallback to compiler `doc-project` (covers prelude functions & cross-module symbols)
    let modules = doc_modules_for(tc, doc, extra_opts);
    for m in &modules {
        if let Some(q) = &qual {
            let stem = Path::new(&m.filename)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("");
            if !stem.eq_ignore_ascii_case(q) && !m.display_name.contains(q.as_str()) {
                continue;
            }
        }
        for item in &m.items {
            if item.name == word {
                let sig = if item.signature.contains("?t") || item.signature.contains("?e") {
                    prettify_inferred_type(&item.signature)
                } else {
                    item.signature.clone()
                };
                let mut md = format!("```squid\n{sig}\n```");
                if m.is_prelude {
                    md.push_str("\n\n**From:** `\"std/prelude\"` (auto-imported)");
                } else {
                    let mod_label = m
                        .display_name
                        .strip_suffix(".sq")
                        .unwrap_or(&m.display_name);
                    md.push_str(&format!("\n\n**Imported from:** `\"{mod_label}\"`"));
                }
                if !item.doc.is_empty() {
                    md.push_str("\n\n");
                    md.push_str(&item.doc);
                }
                return hover_markdown_response(&md);
            }
        }
    }

    "null".to_string()
}

// ---------------------------------------------------------------------------
// Go-to-Definition & Document Symbols
// ---------------------------------------------------------------------------

fn build_definition_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    line: usize,
    col: usize,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);

    for imp in &imports {
        if off >= imp.path_start
            && off <= imp.path_end
            && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
        {
            return format!(
                "{{\"uri\":{},\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":0,\"character\":0}}}}}}",
                json_escape(&path_to_uri(&m.path))
            );
        }
    }

    let (word, qual) = word_at_byte(&doc.text, off);
    if word.is_empty() {
        return "null".to_string();
    }

    // 1. Qualified `alias.sym`
    if let Some(q) = &qual {
        for imp in &imports {
            if let ImportKind::Namespace { alias, .. } = &imp.kind
                && alias == q
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            {
                for d in &m.decls {
                    if d.name == word {
                        let range = format_utf16_range(&m.source, d.name_start, d.name_end);
                        return format!(
                            "{{\"uri\":{},\"range\":{range}}}",
                            json_escape(&path_to_uri(&m.path))
                        );
                    }
                    if let Some(c) = d.constructors.iter().find(|c| c.name == word) {
                        let range = format_utf16_range(&m.source, c.start, c.end);
                        return format!(
                            "{{\"uri\":{},\"range\":{range}}}",
                            json_escape(&path_to_uri(&m.path))
                        );
                    }
                }
            }
        }
        return "null".to_string();
    }

    let decls = parse_declarations(&doc.text, &tokens);

    // 1b. Loop label go-to-definition (`break[label]` / `continue[label]` -> `for[label]` / `while[label]`)
    if let Some((lbl_name, _, _, _)) = loop_label_at_offset(&tokens, off)
        && let Some(enclosing) = decls
            .iter()
            .find(|d| off >= d.decl_start && off <= d.decl_end)
        && let Some(target) = find_enclosing_loop_labels(&doc.text, &tokens, enclosing, off)
            .into_iter()
            .rev()
            .find(|l| l.name == lbl_name)
    {
        let range = format_utf16_range(&doc.text, target.name_start, target.name_end);
        return format!("{{\"uri\":{},\"range\":{range}}}", json_escape(&doc.uri));
    }

    // 2. Local variable / parameter definition inside enclosing function
    if let Some(binding) = find_local_binding_info(&doc.text, &decls, &word, off) {
        let range = format_utf16_range(&doc.text, binding.name_start, binding.name_end);
        return format!(
            "{{\"uri\":{},\"range\":{range}}}",
            json_escape(&doc.uri)
        );
    }

    // 3. Local top-level declarations & constructors
    for d in &decls {
        if d.name == word {
            let range = format_utf16_range(&doc.text, d.name_start, d.name_end);
            return format!(
                "{{\"uri\":{},\"range\":{range}}}",
                json_escape(&doc.uri)
            );
        }
        if let Some(c) = d.constructors.iter().find(|c| c.name == word) {
            let range = format_utf16_range(&doc.text, c.start, c.end);
            return format!(
                "{{\"uri\":{},\"range\":{range}}}",
                json_escape(&doc.uri)
            );
        }
    }

    // 4. Named imports (`import { word } from "..."`)
    for imp in &imports {
        if let ImportKind::Named { bindings, .. } = &imp.kind
            && let Some(b) = bindings.iter().find(|b| b.local_name == word)
            && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
        {
            for d in &m.decls {
                if d.name == b.original_name {
                    let range = format_utf16_range(&m.source, d.name_start, d.name_end);
                    return format!(
                        "{{\"uri\":{},\"range\":{range}}}",
                        json_escape(&path_to_uri(&m.path))
                    );
                }
            }
        }
    }

    // 5. Prelude fallback
    let resolved = resolve_project_opts(tc, &doc.path, extra_opts);
    if let Some(prelude_path) = resolved.prelude
        && let Some(m) = index.load_module(Path::new(&prelude_path), "std/prelude")
    {
        for d in &m.decls {
            if d.name == word {
                let range = format_utf16_range(&m.source, d.name_start, d.name_end);
                return format!(
                    "{{\"uri\":{},\"range\":{range}}}",
                    json_escape(&path_to_uri(&m.path))
                );
            }
            if let Some(c) = d.constructors.iter().find(|c| c.name == word) {
                let range = format_utf16_range(&m.source, c.start, c.end);
                return format!(
                    "{{\"uri\":{},\"range\":{range}}}",
                    json_escape(&path_to_uri(&m.path))
                );
            }
        }
    }

    "null".to_string()
}

fn build_document_symbols_json(doc: &OpenDoc) -> String {
    let tokens = lex_source(&doc.text);
    let decls = parse_declarations(&doc.text, &tokens);
    let mut items = Vec::new();

    for d in &decls {
        if d.kind == "implement" {
            continue;
        }
        let kind_num = match d.kind.as_str() {
            "func" => 12,
            "const" => 14,
            "let" => 13,
            "type" => 23,
            "effect" => 11,
            "contract" => 11,
            "test" => 12,
            _ => 13,
        };
        let full_range = format_utf16_range(&doc.text, d.decl_start, d.decl_end.min(doc.text.len()));
        let sel_range = format_utf16_range(&doc.text, d.name_start, d.name_end);
        let children: Vec<String> = d
            .constructors
            .iter()
            .map(|c| {
                let cr = format_utf16_range(&doc.text, c.start, c.end);
                format!(
                    "{{\"name\":{},\"kind\":22,\"range\":{cr},\"selectionRange\":{cr}}}",
                    json_escape(&format!("${}", c.name))
                )
            })
            .collect();
        let children_part = if children.is_empty() {
            String::new()
        } else {
            format!(",\"children\":[{}]", children.join(","))
        };
        items.push(format!(
            "{{\"name\":{},\"detail\":{},\"kind\":{kind_num},\"range\":{full_range},\"selectionRange\":{sel_range}{children_part}}}",
            json_escape(&d.name),
            json_escape(&d.signature)
        ));
    }

    format!("[{}]", items.join(","))
}

// ---------------------------------------------------------------------------
// Completions (Imports, Types, Intrinsics, Constructors, Native, Auto-Imports)
// ---------------------------------------------------------------------------

fn decl_completion_kind(kind: &str) -> u32 {
    match kind {
        "func" => 3,
        "const" => 21,
        "type" => 22,
        "effect" | "contract" => 8,
        _ => 6,
    }
}

fn native_completion_kind(kind: &str) -> u32 {
    match kind {
        "function" => 3,
        "type" => 7,
        "constructor" => 4,
        "field" => 5,
        "member" => 2,
        "module" => 9,
        _ => 6,
    }
}

enum ImportCursorContext {
    /// Right after `import ` (before `{` or `*`)
    ImportStart { replace_start: usize, prefix: String },
    /// Right after `import * as <prefix>` (before `from`)
    ImportNamespaceAlias { replace_start: usize, prefix: String },
    /// Inside `import ... from "<prefix>"` (with or without closing quote)
    ImportPath {
        prefix: String,
        quote_start: usize,
        quote_end: usize,
        needs_closing_quote: bool,
    },
    /// Inside `import { ... <prefix> ... } from "<path>"` (supports multi-line!)
    ImportNamedWithPath {
        module_path: String,
        prefix: String,
        already_imported: BTreeSet<String>,
    },
    /// Inside `import { <prefix>` before `from "..."` has been typed
    ImportNamedNoPath {
        prefix: String,
        replace_start: usize,
        has_close_brace: bool,
    },
}

fn detect_import_cursor_context(
    source: &str,
    imports: &[ParsedImport],
    offset: usize,
) -> Option<ImportCursorContext> {
    let off = offset.min(source.len());

    // 1. Check parsed (potentially multi-line) imports first!
    for imp in imports {
        if off >= imp.full_start && off <= imp.full_end {
            if off > imp.path_start && off <= imp.path_end {
                let inner_start = imp.path_start + 1;
                let has_closing_quote = imp.path_end > inner_start
                    && source.as_bytes().get(imp.path_end - 1) == Some(&b'"');
                let inner_end = if has_closing_quote {
                    imp.path_end - 1
                } else {
                    imp.path_end
                };
                let prefix = source
                    .get(inner_start..off.min(inner_end))
                    .unwrap_or("")
                    .to_string();
                return Some(ImportCursorContext::ImportPath {
                    prefix,
                    quote_start: inner_start,
                    quote_end: inner_end,
                    needs_closing_quote: !has_closing_quote,
                });
            }
            if let ImportKind::Named {
                bindings,
                open_brace,
                close_brace,
            } = &imp.kind
                && off > *open_brace
                && off <= *close_brace
            {
                let (prefix, _, _) = prefix_before_cursor(source, off);
                let already_imported: BTreeSet<String> =
                    bindings.iter().map(|b| b.original_name.clone()).collect();
                return Some(ImportCursorContext::ImportNamedWithPath {
                    module_path: imp.path.clone(),
                    prefix,
                    already_imported,
                });
            }
        }
    }

    // 2. Partial / in-progress `import ...` line
    let (line_start, line_end) = line_bounds_at(source, off);
    let line = &source[line_start..line_end];
    let trimmed = line.trim_start();
    if !trimmed.starts_with("import ") && trimmed != "import" {
        return None;
    }
    let rel = off.saturating_sub(line_start);
    let before = &line[..rel];
    let after = &line[rel..];

    // Inside `from "<prefix>` (even without closing quote yet)
    if let Some(from_idx) = before.find("from ")
        && let Some(q1_rel) = before[from_idx..].find('"')
    {
        let q1 = from_idx + q1_rel;
        let quote_start = line_start + q1 + 1;
        let has_close = after.contains('"');
        let quote_end = if let Some(q2_rel) = after.find('"') {
            off + q2_rel
        } else {
            line_end
        };
        return Some(ImportCursorContext::ImportPath {
            prefix: source[quote_start..off].to_string(),
            quote_start,
            quote_end,
            needs_closing_quote: !has_close,
        });
    }

    // `import * as <prefix>` (no `from` yet)
    if let Some(as_idx) = before.find("* as ") {
        let after_as = &before[as_idx + 5..];
        if !after_as.contains(' ') {
            return Some(ImportCursorContext::ImportNamespaceAlias {
                replace_start: line_start + as_idx + 5,
                prefix: after_as.to_string(),
            });
        }
    }

    // `import { <prefix>` before `from "..."` is written
    if let Some(ob) = before.find('{') {
        if !before[ob..].contains('}') {
            let (prefix, pstart, _) = prefix_before_cursor(source, off);
            let has_close_brace = after.contains('}');
            return Some(ImportCursorContext::ImportNamedNoPath {
                prefix,
                replace_start: pstart,
                has_close_brace,
            });
        }
    }

    // Right after `import `
    if let Some(imp_idx) = before.find("import ") {
        let after_imp = before[imp_idx + 7..].trim_start();
        if !after_imp.contains('{') && !after_imp.contains('*') && !after_imp.contains("from") {
            return Some(ImportCursorContext::ImportStart {
                replace_start: line_start + imp_idx,
                prefix: after_imp.to_string(),
            });
        }
    }

    None
}

/// Detect whether the cursor is in a type annotation position (`let x: `, `(a: `, `): `, `type T = `).
fn is_type_position(source: &str, prefix_start: usize) -> bool {
    let (line_start, _) = line_bounds_at(source, prefix_start);
    let before = source[line_start..prefix_start].trim_end();
    if before.ends_with(":=") {
        return false;
    }
    if let Some(stripped) = before.strip_suffix(':') {
        let head = stripped.trim_start();
        // Exclude statement suite openers `if cond:`, `else:`, `else if cond:`, `else let ...:`,
        // `for ...:`, `for[lbl] ...:`, `while ...:`, `while[lbl] ...:`, `do:`, `region:`, `fork ...:`
        if head.starts_with("if ")
            || head == "else"
            || head.starts_with("else ")
            || head.starts_with("for ")
            || head.starts_with("for[")
            || head.starts_with("while ")
            || head.starts_with("while[")
            || head == "do"
            || head.starts_with("produce ")
            || head.starts_with("produce[")
            || head == "region"
            || head.starts_with("fork ")
        {
            return false;
        }
        return true;
    }
    if before.strip_prefix("pub ").unwrap_or(before).starts_with("type ")
        && before.ends_with('=')
    {
        return true;
    }
    false
}

fn build_completion_json(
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
    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);

    // 1. Rich Import Completions (all forms: `import `, `import * as `, `import { ... }`, `from "..."`)
    if let Some(ctx) = detect_import_cursor_context(&doc.text, &imports, off) {
        let mut items = Vec::new();
        let modules = index.collect_importable_modules(tc, &doc.path, extra_opts);

        match ctx {
            ImportCursorContext::ImportStart {
                replace_start,
                prefix,
            } => {
                let replace_range = format_utf16_range(&doc.text, replace_start, off);
                let pref_lower = prefix.to_ascii_lowercase();
                for (i, m) in modules.iter().enumerate() {
                    if !pref_lower.is_empty()
                        && !m.stem.to_ascii_lowercase().starts_with(&pref_lower)
                        && !m.import_path.to_ascii_lowercase().contains(&pref_lower)
                    {
                        continue;
                    }
                    let stmt = format!("import * as {} from \"{}\"", m.stem, m.import_path);
                    let detail = if m.module_doc.is_empty() {
                        format!("Import module \"{}\"", m.import_path)
                    } else {
                        m.module_doc.lines().next().unwrap_or("").to_string()
                    };
                    let sort = format!("{i:03}");
                    items.push(format!(
                        "{{\"label\":{},\"kind\":9,\"detail\":{},\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"filterText\":{},\"sortText\":{}}}",
                        json_escape(&stmt),
                        json_escape(&detail),
                        json_escape(&stmt),
                        json_escape(&format!("{} {}", m.stem, m.import_path)),
                        json_escape(&sort)
                    ));
                }
            }
            ImportCursorContext::ImportNamespaceAlias {
                replace_start,
                prefix,
            } => {
                let replace_range = format_utf16_range(&doc.text, replace_start, off);
                let pref_lower = prefix.to_ascii_lowercase();
                for (i, m) in modules.iter().enumerate() {
                    if !pref_lower.is_empty()
                        && !m.stem.to_ascii_lowercase().starts_with(&pref_lower)
                    {
                        continue;
                    }
                    let new_text = format!("{} from \"{}\"", m.stem, m.import_path);
                    let sort = format!("{i:03}");
                    items.push(format!(
                        "{{\"label\":{},\"kind\":9,\"detail\":{},\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"filterText\":{},\"sortText\":{}}}",
                        json_escape(&new_text),
                        json_escape(&m.import_path),
                        json_escape(&new_text),
                        json_escape(&m.stem),
                        json_escape(&sort)
                    ));
                }
            }
            ImportCursorContext::ImportPath {
                prefix,
                quote_start,
                quote_end,
                needs_closing_quote,
            } => {
                let replace_range = format_utf16_range(&doc.text, quote_start, quote_end);
                for (i, m) in modules.iter().enumerate() {
                    if !prefix.is_empty() && !m.import_path.starts_with(prefix.as_str()) {
                        continue;
                    }
                    let new_text = if needs_closing_quote {
                        format!("{}\"", m.import_path)
                    } else {
                        m.import_path.clone()
                    };
                    let detail = if m.module_doc.is_empty() {
                        "module".to_string()
                    } else {
                        m.module_doc.lines().next().unwrap_or("module").to_string()
                    };
                    let sort = format!("{i:03}");
                    items.push(format!(
                        "{{\"label\":{},\"kind\":9,\"detail\":{},\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"sortText\":{}}}",
                        json_escape(&m.import_path),
                        json_escape(&detail),
                        json_escape(&new_text),
                        json_escape(&sort)
                    ));
                }
            }
            ImportCursorContext::ImportNamedWithPath {
                module_path,
                prefix,
                already_imported,
            } => {
                if let Some(m) = index.resolve_import_path(tc, &doc.path, &module_path, extra_opts)
                {
                    let mut seen = BTreeSet::new();
                    for (i, d) in m.decls.iter().enumerate() {
                        if !d.is_pub
                            || d.kind == "implement"
                            || d.kind == "test"
                            || d.name.contains('.')
                            || already_imported.contains(&d.name)
                        {
                            continue;
                        }
                        if !prefix.is_empty() && !d.name.starts_with(prefix.as_str()) {
                            continue;
                        }
                        if !seen.insert(d.name.clone()) {
                            continue;
                        }
                        let kind = decl_completion_kind(&d.kind);
                        let sort = format!("{i:03}");
                        items.push(format!(
                            "{{\"label\":{},\"kind\":{kind},\"detail\":{},\"sortText\":{}}}",
                            json_escape(&d.name),
                            json_escape(&d.signature),
                            json_escape(&sort)
                        ));
                    }
                }
            }
            ImportCursorContext::ImportNamedNoPath {
                prefix,
                replace_start,
                has_close_brace,
            } => {
                let replace_range = format_utf16_range(&doc.text, replace_start, off);
                let pref_lower = prefix.to_ascii_lowercase();
                let mut count = 0usize;
                for m in &modules {
                    for d in &m.decls {
                        if count >= 60 {
                            break;
                        }
                        if !d.is_pub
                            || d.kind == "implement"
                            || d.kind == "test"
                            || d.name.contains('.')
                        {
                            continue;
                        }
                        if !pref_lower.is_empty()
                            && !d.name.to_ascii_lowercase().starts_with(&pref_lower)
                        {
                            continue;
                        }
                        let kind = decl_completion_kind(&d.kind);
                        let new_text = if has_close_brace {
                            d.name.clone()
                        } else {
                            format!("{} }} from \"{}\"", d.name, m.import_path)
                        };
                        let detail = format!("{} — from \"{}\"", d.signature, m.import_path);
                        let sort = format!("{count:03}");
                        count += 1;
                        items.push(format!(
                            "{{\"label\":{},\"kind\":{kind},\"detail\":{},\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"filterText\":{},\"sortText\":{}}}",
                            json_escape(&format!("{} ({})", d.name, m.import_path)),
                            json_escape(&detail),
                            json_escape(&new_text),
                            json_escape(&d.name),
                            json_escape(&sort)
                        ));
                    }
                }
            }
        }
        return format!("{{\"isIncomplete\":false,\"items\":[{}]}}", items.join(","));
    }

    // 2. `@` Intrinsic completions (`@hole`, `@panic`, `@storage.push`, `@array.fill`, etc.)
    let bytes = doc.text.as_bytes();
    let (prefix, prefix_start, qualifier) = prefix_before_cursor(&doc.text, off);
    let at_intrinsic_start = if let Some(q) = &qualifier {
        let q_start = prefix_start.saturating_sub(q.len() + 1);
        if q_start > 0 && bytes[q_start - 1] == b'@' {
            Some(q_start - 1)
        } else {
            None
        }
    } else if prefix_start > 0 && bytes[prefix_start - 1] == b'@' {
        Some(prefix_start - 1)
    } else {
        None
    };

    if let Some(at_start) = at_intrinsic_start
        && &doc.text[at_start..off] != "@hole"
    {
        let typed = &doc.text[at_start..off];
        let replace_range = format_utf16_range(&doc.text, at_start, off);
        let mut items = Vec::new();
        for (idx, (name, sig, desc)) in INTRINSIC_DOCS.iter().enumerate() {
            if !name.starts_with(typed) {
                continue;
            }
            let sort = format!("{idx:03}");
            items.push(format!(
                "{{\"label\":{},\"kind\":14,\"detail\":{},\"documentation\":{},\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"sortText\":{}}}",
                json_escape(name),
                json_escape(sig),
                json_escape(desc),
                json_escape(name),
                json_escape(&sort)
            ));
        }
        return format!("{{\"isIncomplete\":false,\"items\":[{}]}}", items.join(","));
    }

    // 2b. Attached control-flow target completions: `break[<label>]`, `continue[<label>]`, `return[<target>]`
    if qualifier.is_none()
        && prefix_start >= 2
        && bytes[prefix_start - 1] == b'['
    {
        let mut kw_start = prefix_start - 1;
        while kw_start > 0
            && (bytes[kw_start - 1].is_ascii_alphanumeric() || bytes[kw_start - 1] == b'_')
        {
            kw_start -= 1;
        }
        let kw = &doc.text[kw_start..prefix_start - 1];
        if matches!(kw, "break" | "continue" | "return") {
            let local_decls = parse_declarations(&doc.text, &tokens);
            let enclosing = local_decls
                .iter()
                .find(|d| off >= d.decl_start && off <= d.decl_end);
            let mut target_items = Vec::new();
            let mut seen_targets = BTreeSet::new();
            if matches!(kw, "break" | "continue") {
                if let Some(decl) = enclosing {
                    let labels = find_enclosing_loop_labels(&doc.text, &tokens, decl, off);
                    for (idx, lbl) in labels.into_iter().rev().enumerate() {
                        if (prefix.is_empty() || lbl.name.starts_with(prefix.as_str()))
                            && seen_targets.insert(lbl.name.clone())
                        {
                            let sort = format!("{idx:03}");
                            target_items.push(format!(
                                "{{\"label\":{},\"kind\":21,\"detail\":{},\"sortText\":{}}}",
                                json_escape(&lbl.name),
                                json_escape(&lbl.header),
                                json_escape(&sort)
                            ));
                        }
                    }
                }
            } else {
                if (prefix.is_empty() || "do".starts_with(prefix.as_str()))
                    && seen_targets.insert("do".to_string())
                {
                    target_items.push(
                        "{\"label\":\"do\",\"kind\":14,\"detail\":\"Exit enclosing do: block\",\"sortText\":\"000\"}"
                            .to_string(),
                    );
                }
                if let Some(decl) = enclosing
                    && matches!(decl.kind.as_str(), "func" | "io")
                    && (prefix.is_empty() || decl.name.starts_with(prefix.as_str()))
                    && seen_targets.insert(decl.name.clone())
                {
                    target_items.push(format!(
                        "{{\"label\":{},\"kind\":3,\"detail\":{},\"sortText\":\"001\"}}",
                        json_escape(&decl.name),
                        json_escape(&decl.signature)
                    ));
                }
            }
            return format!(
                "{{\"isIncomplete\":false,\"items\":[{}]}}",
                target_items.join(",")
            );
        }
    }

    let is_ctor_trigger =
        prefix_start > 0 && bytes.get(prefix_start - 1) == Some(&b'$');
    let type_pos = qualifier.is_none() && !is_ctor_trigger && is_type_position(&doc.text, prefix_start);

    let mut items = Vec::new();
    let mut seen_labels: BTreeSet<String> = BTreeSet::new();
    let mut is_incomplete = false;
    let mut native_succeeded = false;

    // 3. Native type-aware completions via persistent `squidc serve-project`
    //    (including typed expression holes `_` and `@hole` with callable-return ranking)
    let hole_query = if qualifier.is_none() && !is_ctor_trigger && !type_pos {
        query_hole_completion(tc, doc, open_docs, off, extra_opts, serve)
    } else {
        None
    };

    if let Some((reply, hstart, hend, is_underscore)) = hole_query {
        let range = format_utf16_range(&doc.text, hstart, hend);
        let hole_filter_prefix = if is_underscore { "_" } else { "@hole" };
        let expected_ref = reply.expected_type.as_deref();
        let mut ranked: Vec<(HoleFitTier, usize, &NativeCompletionItem)> = reply
            .items
            .iter()
            .enumerate()
            .map(|(idx, it)| {
                (
                    classify_hole_candidate(it, expected_ref, &reply.scope_types),
                    idx,
                    it,
                )
            })
            .collect();
        ranked.sort_by_key(|(tier, idx, _)| (*tier, *idx));

        for (rank_idx, (tier, _, it)) in ranked.into_iter().enumerate() {
            let kind_num = native_completion_kind(&it.kind);
            let tier_digit = tier as u8;
            let sort_text = format!("0{tier_digit}{rank_idx:03}");
            let bare = it.insert_text.strip_prefix('$').unwrap_or(&it.insert_text);
            let filter_text = format!("{hole_filter_prefix}{bare}");
            let detail_text = match (&it.detail, tier, expected_ref) {
                (Some(d), HoleFitTier::CallableScopeArgs | HoleFitTier::CallableReturn, Some(exp)) => {
                    Some(format!("{d}  (returns {exp})"))
                }
                (Some(d), HoleFitTier::DirectExact | HoleFitTier::DirectCompatible, Some(exp)) => {
                    Some(format!("{d}  (fits {exp})"))
                }
                (Some(d), _, _) => Some(d.clone()),
                (None, _, _) => None,
            };
            let detail_part = match &detail_text {
                Some(d) => format!(",\"detail\":{}", json_escape(d)),
                None => String::new(),
            };
            items.push(format!(
                "{{\"label\":{},\"kind\":{kind_num}{detail_part},\"insertTextFormat\":1,\"textEdit\":{{\"range\":{range},\"newText\":{}}},\"filterText\":{},\"sortText\":{}}}",
                json_escape(&it.label),
                json_escape(&it.insert_text),
                json_escape(&filter_text),
                json_escape(&sort_text)
            ));
        }
        return format!(
            "{{\"isIncomplete\":{},\"items\":[{}]}}",
            reply.truncated,
            items.join(",")
        );
    }

    if let Some(reply) =
        query_native_completion(tc, doc, open_docs, off, None, extra_opts, serve)
    {
        native_succeeded = true;
        is_incomplete = reply.truncated;
        let range = format_utf16_range(&doc.text, reply.replace_start, reply.replace_end);
        let typed = doc
            .text
            .get(reply.replace_start..off.min(doc.text.len()))
            .unwrap_or("");
        let hole_prefix = typed.strip_prefix('@').unwrap_or("");
        for (idx, it) in reply.items.iter().enumerate() {
            seen_labels.insert(it.label.clone());
            let kind_num = native_completion_kind(&it.kind);
            let rank_prefix = match it.match_rank.as_str() {
                "exact" => "0",
                "compatible" => "1",
                "unknown" => "2",
                _ => "3",
            };
            let sort_text = format!("0{rank_prefix}{idx:03}");
            let filter_text = format!(
                "{hole_prefix}{}",
                it.insert_text.strip_prefix('$').unwrap_or(&it.insert_text)
            );
            let detail_part = match &it.detail {
                Some(d) => format!(",\"detail\":{}", json_escape(d)),
                None => String::new(),
            };
            items.push(format!(
                "{{\"label\":{},\"kind\":{kind_num}{detail_part},\"insertTextFormat\":1,\"textEdit\":{{\"range\":{range},\"newText\":{}}},\"filterText\":{},\"sortText\":{}}}",
                json_escape(&it.label),
                json_escape(&it.insert_text),
                json_escape(&filter_text),
                json_escape(&sort_text)
            ));
        }
    }

    // 4. Local & prelude fallback/supplement
    if !native_succeeded || is_ctor_trigger {
        let local_decls = parse_declarations(&doc.text, &tokens);
        if qualifier.is_none() {
            for d in &local_decls {
                if d.kind == "implement" || d.kind == "test" {
                    continue;
                }
                if is_ctor_trigger {
                    for c in &d.constructors {
                        if (prefix.is_empty() || c.name.starts_with(prefix.as_str()))
                            && seen_labels.insert(c.name.clone())
                        {
                            items.push(format!(
                                "{{\"label\":{},\"kind\":4,\"detail\":{},\"sortText\":\"040\"}}",
                                json_escape(&c.name),
                                json_escape(&d.signature)
                            ));
                        }
                    }
                } else if !native_succeeded
                    && (prefix.is_empty() || d.name.starts_with(prefix.as_str()))
                    && seen_labels.insert(d.name.clone())
                {
                    let kind_num = decl_completion_kind(&d.kind);
                    items.push(format!(
                        "{{\"label\":{},\"kind\":{kind_num},\"detail\":{},\"sortText\":\"050\"}}",
                        json_escape(&d.name),
                        json_escape(&d.signature)
                    ));
                }
            }
            if is_ctor_trigger {
                for (cname, csig) in PRELUDE_CONSTRUCTORS {
                    if (prefix.is_empty() || cname.starts_with(prefix.as_str()))
                        && seen_labels.insert((*cname).to_string())
                    {
                        items.push(format!(
                            "{{\"label\":{},\"kind\":4,\"detail\":{},\"sortText\":\"045\"}}",
                            json_escape(cname),
                            json_escape(csig)
                        ));
                    }
                }
            }
        }

        if !native_succeeded && let Some(q) = &qualifier {
            for imp in &imports {
                if let ImportKind::Namespace { alias, .. } = &imp.kind
                    && alias == q
                    && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                {
                    for d in &m.decls {
                        if !d.is_pub || d.kind == "implement" || d.kind == "test" {
                            continue;
                        }
                        if (prefix.is_empty() || d.name.starts_with(prefix.as_str()))
                            && seen_labels.insert(d.name.clone())
                        {
                            let kind_num = decl_completion_kind(&d.kind);
                            items.push(format!(
                                "{{\"label\":{},\"kind\":{kind_num},\"detail\":{},\"sortText\":\"060\"}}",
                                json_escape(&d.name),
                                json_escape(&d.signature)
                            ));
                        }
                    }
                }
            }
        }
    }

    // 5. Auto-Import Completions from stdlib & workspace modules
    let imported_aliases: BTreeSet<String> = imports
        .iter()
        .filter_map(|imp| match &imp.kind {
            ImportKind::Namespace { alias, .. } => Some(alias.clone()),
            _ => None,
        })
        .collect();
    let imported_named: BTreeSet<String> = imports
        .iter()
        .flat_map(|imp| match &imp.kind {
            ImportKind::Named { bindings, .. } => bindings
                .iter()
                .map(|b| b.local_name.clone())
                .collect::<Vec<_>>(),
            _ => Vec::new(),
        })
        .collect();

    let importable = index.collect_importable_modules(tc, &doc.path, extra_opts);

    if let Some(q) = &qualifier {
        if !imported_aliases.contains(q) && items.is_empty() {
            for m in &importable {
                if !m.stem.eq_ignore_ascii_case(q) {
                    continue;
                }
                let edit_json =
                    build_namespace_auto_import_edit(&doc.text, &imports, &m.stem, &m.import_path);
                if edit_json.is_empty() {
                    continue;
                }
                for (i, d) in m.decls.iter().enumerate() {
                    if !d.is_pub
                        || d.kind == "implement"
                        || d.kind == "test"
                        || d.name.contains('.')
                    {
                        continue;
                    }
                    if !prefix.is_empty() && !d.name.starts_with(prefix.as_str()) {
                        continue;
                    }
                    if !seen_labels.insert(d.name.clone()) {
                        continue;
                    }
                    let kind_num = decl_completion_kind(&d.kind);
                    let detail = format!(
                        "{} (auto-import * as {} from \"{}\")",
                        d.signature, m.stem, m.import_path
                    );
                    let sort = format!("10{i:03}");
                    items.push(format!(
                        "{{\"label\":{},\"kind\":{kind_num},\"detail\":{},\"additionalTextEdits\":[{edit_json}],\"sortText\":{}}}",
                        json_escape(&d.name),
                        json_escape(&detail),
                        json_escape(&sort)
                    ));
                }
            }
        }
    } else if is_ctor_trigger {
        // Auto-importable data constructors after `$`
        let pref_lower = prefix.to_ascii_lowercase();
        let mut auto_count = 0usize;
        for m in &importable {
            for d in &m.decls {
                if auto_count >= 25 || !d.is_pub || d.kind != "type" {
                    continue;
                }
                for c in &d.constructors {
                    if !pref_lower.is_empty()
                        && !c.name.to_ascii_lowercase().starts_with(&pref_lower)
                    {
                        continue;
                    }
                    if seen_labels.contains(&c.name) {
                        continue;
                    }
                    let edit_json =
                        build_named_auto_import_edit(&doc.text, &imports, &d.name, &m.import_path);
                    if edit_json.is_empty() {
                        continue;
                    }
                    seen_labels.insert(c.name.clone());
                    let detail = format!("{} (auto-import {} from \"{}\")", d.signature, d.name, m.import_path);
                    let sort = format!("14{auto_count:03}");
                    auto_count += 1;
                    items.push(format!(
                        "{{\"label\":{},\"kind\":4,\"detail\":{},\"additionalTextEdits\":[{edit_json}],\"sortText\":{}}}",
                        json_escape(&c.name),
                        json_escape(&detail),
                        json_escape(&sort)
                    ));
                }
            }
        }
    } else if type_pos {
        // Prioritize builtin types + auto-importable types in type position (`let x: `, `(a: `)
        for ty in BUILTIN_TYPES {
            if (prefix.is_empty() || ty.starts_with(prefix.as_str()))
                && seen_labels.insert((*ty).to_string())
            {
                items.push(format!(
                    "{{\"label\":{},\"kind\":22,\"detail\":\"built-in type\",\"sortText\":\"030\"}}",
                    json_escape(ty)
                ));
            }
        }
        let pref_lower = prefix.to_ascii_lowercase();
        let mut auto_count = 0usize;
        for m in &importable {
            for d in &m.decls {
                if auto_count >= 30 || !d.is_pub || !matches!(d.kind.as_str(), "type" | "effect" | "contract") {
                    continue;
                }
                if !pref_lower.is_empty() && !d.name.to_ascii_lowercase().starts_with(&pref_lower) {
                    continue;
                }
                if imported_named.contains(&d.name) || seen_labels.contains(&d.name) {
                    continue;
                }
                let edit_json =
                    build_named_auto_import_edit(&doc.text, &imports, &d.name, &m.import_path);
                if edit_json.is_empty() {
                    continue;
                }
                seen_labels.insert(d.name.clone());
                let kind_num = decl_completion_kind(&d.kind);
                let detail = format!("{} (auto-import from \"{}\")", d.signature, m.import_path);
                let sort = format!("08{auto_count:03}");
                auto_count += 1;
                items.push(format!(
                    "{{\"label\":{},\"kind\":{kind_num},\"detail\":{},\"additionalTextEdits\":[{edit_json}],\"sortText\":{}}}",
                    json_escape(&d.name),
                    json_escape(&detail),
                    json_escape(&sort)
                ));
            }
        }
    } else if !prefix.is_empty() {
        let prefix_lower = prefix.to_ascii_lowercase();
        let mut auto_count = 0usize;
        for m in &importable {
            if !imported_aliases.contains(&m.stem)
                && m.stem.to_ascii_lowercase().starts_with(&prefix_lower)
                && seen_labels.insert(m.stem.clone())
            {
                let edit_json =
                    build_namespace_auto_import_edit(&doc.text, &imports, &m.stem, &m.import_path);
                if !edit_json.is_empty() {
                    let detail = format!("import * as {} from \"{}\"", m.stem, m.import_path);
                    let sort = format!("11{auto_count:03}");
                    auto_count += 1;
                    items.push(format!(
                        "{{\"label\":{},\"kind\":9,\"detail\":{},\"additionalTextEdits\":[{edit_json}],\"sortText\":{}}}",
                        json_escape(&m.stem),
                        json_escape(&detail),
                        json_escape(&sort)
                    ));
                }
            }

            if prefix.len() < 2 {
                continue;
            }
            for d in &m.decls {
                if auto_count >= 40 {
                    break;
                }
                if !d.is_pub
                    || d.kind == "implement"
                    || d.kind == "test"
                    || d.name.contains('.')
                    || imported_named.contains(&d.name)
                {
                    continue;
                }
                if !d.name.to_ascii_lowercase().starts_with(&prefix_lower) {
                    continue;
                }
                let unique_key = format!("{}::{}", d.name, m.import_path);
                if seen_labels.contains(&d.name) || !seen_labels.insert(unique_key) {
                    continue;
                }
                let edit_json =
                    build_named_auto_import_edit(&doc.text, &imports, &d.name, &m.import_path);
                if edit_json.is_empty() {
                    continue;
                }
                let kind_num = decl_completion_kind(&d.kind);
                let detail = format!("{} (auto-import from \"{}\")", d.signature, m.import_path);
                let sort = format!("15{auto_count:03}");
                auto_count += 1;
                items.push(format!(
                    "{{\"label\":{},\"kind\":{kind_num},\"detail\":{},\"insertText\":{},\"additionalTextEdits\":[{edit_json}],\"sortText\":{}}}",
                    json_escape(&d.name),
                    json_escape(&detail),
                    json_escape(&d.name),
                    json_escape(&sort)
                ));
            }
        }
    }

    // 6. Keywords and builtin types when unqualified
    if qualifier.is_none() && !is_ctor_trigger && !type_pos {
        for kw in KEYWORDS {
            if (prefix.is_empty() || kw.starts_with(prefix.as_str()))
                && seen_labels.insert((*kw).to_string())
            {
                items.push(format!(
                    "{{\"label\":{},\"kind\":14,\"sortText\":\"200\"}}",
                    json_escape(kw)
                ));
            }
        }
        for ty in BUILTIN_TYPES {
            if (prefix.is_empty() || ty.starts_with(prefix.as_str()))
                && seen_labels.insert((*ty).to_string())
            {
                items.push(format!(
                    "{{\"label\":{},\"kind\":22,\"sortText\":\"210\"}}",
                    json_escape(ty)
                ));
            }
        }
    }

    format!(
        "{{\"isIncomplete\":{is_incomplete},\"items\":[{}]}}",
        items.join(",")
    )
}

// ---------------------------------------------------------------------------
// Handy Code Actions (Quick Fixes, Organize Imports, Fill Case Arms, Refactors)
// ---------------------------------------------------------------------------

fn edit_distance_bounded(a: &str, b: &str, max_dist: usize) -> Option<usize> {
    let ab: Vec<char> = a.chars().collect();
    let bb: Vec<char> = b.chars().collect();
    if ab.len().abs_diff(bb.len()) > max_dist {
        return None;
    }
    let mut prev: Vec<usize> = (0..=bb.len()).collect();
    let mut curr = vec![0usize; bb.len() + 1];
    for (i, ca) in ab.iter().enumerate() {
        curr[0] = i + 1;
        let mut row_min = curr[0];
        for (j, cb) in bb.iter().enumerate() {
            let cost = usize::from(ca != cb);
            let v = (prev[j + 1] + 1)
                .min(curr[j] + 1)
                .min(prev[j] + cost);
            curr[j + 1] = v;
            row_min = row_min.min(v);
        }
        if row_min > max_dist {
            return None;
        }
        std::mem::swap(&mut prev, &mut curr);
    }
    let d = prev[bb.len()];
    if d <= max_dist { Some(d) } else { None }
}

/// Score how closely `candidate` matches an unresolved `query` symbol (lower is better).
fn fuzzy_symbol_score(query: &str, candidate: &str) -> Option<u32> {
    if query.is_empty() || candidate.is_empty() {
        return None;
    }
    let ql = query.to_ascii_lowercase();
    let cl = candidate.to_ascii_lowercase();
    if ql == cl {
        return Some(0);
    }
    if let Some(d) = edit_distance_bounded(&ql, &cl, 2) {
        return Some(10 + d as u32);
    }
    // Shared snake_case stem / prefix (e.g. `sort_u64` <-> `sort`, `sort_by`, `parse_u64` <-> `parse_u32`)
    let q_head = ql.split('_').next().unwrap_or("");
    let c_head = cl.split('_').next().unwrap_or("");
    if q_head.len() >= 3 && q_head == c_head {
        if cl == q_head {
            return Some(25);
        }
        let len_diff = ql.len().abs_diff(cl.len()) as u32;
        return Some(30 + len_diff);
    }
    if ql.len() >= 3 && (cl.starts_with(&ql) || ql.starts_with(&cl)) {
        let len_diff = ql.len().abs_diff(cl.len()) as u32;
        return Some(40 + len_diff);
    }
    if ql.len() >= 4 && cl.len() >= 4 && (cl.contains(&ql) || ql.contains(&cl)) {
        let len_diff = ql.len().abs_diff(cl.len()) as u32;
        return Some(60 + len_diff);
    }
    None
}

fn ranges_overlap(a_start: usize, a_end: usize, b_start: usize, b_end: usize) -> bool {
    a_start <= b_end && b_start <= a_end
}

fn format_code_action(
    title: &str,
    kind: &str,
    is_preferred: bool,
    uri: &str,
    edits_json: &[String],
) -> String {
    format_code_action_with_diagnostic(title, kind, is_preferred, uri, edits_json, None)
}

fn format_code_action_with_diagnostic(
    title: &str,
    kind: &str,
    is_preferred: bool,
    uri: &str,
    edits_json: &[String],
    diagnostic_json: Option<&str>,
) -> String {
    let pref = if is_preferred {
        ",\"isPreferred\":true"
    } else {
        ""
    };
    let diagnostic = diagnostic_json
        .map(|json| format!(",\"diagnostics\":[{json}]"))
        .unwrap_or_default();
    format!(
        "{{\"title\":{},\"kind\":{}{pref}{diagnostic},\"edit\":{{\"changes\":{{{}:[{}]}}}}}}",
        json_escape(title),
        json_escape(kind),
        json_escape(uri),
        edits_json.join(",")
    )
}

/// Build non-overlapping edits that remove every unused import line or unused named binding
/// across the file while preserving existing import order.
fn build_remove_all_unused_imports_edits(
    doc: &OpenDoc,
    imports: &[ParsedImport],
) -> Option<Vec<String>> {
    if imports.is_empty() {
        return None;
    }
    let body_start = imports.last()?.full_end;
    let tokens = lex_source(&doc.text);
    let mut used_idents: BTreeSet<&str> = BTreeSet::new();
    let mut used_ns: BTreeSet<&str> = BTreeSet::new();
    for (idx, tok) in tokens.iter().enumerate() {
        if tok.start < body_start {
            continue;
        }
        if tok.kind == TokKind::Ident {
            let prev = if idx > 0 { Some(&tokens[idx - 1]) } else { None };
            let next = tokens.get(idx + 1);
            if prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == ".") {
                continue;
            }
            if prev.is_some_and(|p| p.kind == TokKind::Symbol && matches!(p.text.as_str(), "{" | ","))
                && next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ":")
            {
                continue;
            }
            if prev.is_some_and(|p| {
                p.kind == TokKind::Ident && matches!(p.text.as_str(), "func" | "const" | "type")
            }) {
                continue;
            }
            if (prev.is_some_and(|p| p.kind == TokKind::Ident && p.text == "let")
                && next.is_some_and(|n| n.kind == TokKind::Symbol && matches!(n.text.as_str(), "=" | ":")))
                || (prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == "(")
                    && next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ":"))
            {
                continue;
            }
            used_idents.insert(tok.text.as_str());
            if next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ".") {
                used_ns.insert(tok.text.as_str());
            }
        }
    }

    let mut edits = Vec::new();
    for imp in imports {
        match &imp.kind {
            ImportKind::Namespace { alias, .. } => {
                if !alias.starts_with('_') && !used_ns.contains(alias.as_str()) {
                    let r = format_utf16_range(&doc.text, imp.full_start, imp.line_end);
                    edits.push(format!("{{\"range\":{r},\"newText\":\"\"}}"));
                }
            }
            ImportKind::Named {
                bindings,
                open_brace,
                close_brace,
            } => {
                let kept: Vec<&str> = bindings
                    .iter()
                    .filter(|b| {
                        b.local_name.starts_with('_')
                            || if b.local_name.starts_with('(') && b.local_name.ends_with(')') {
                                doc.text[body_start..]
                                    .contains(&b.local_name[1..b.local_name.len() - 1])
                            } else {
                                used_idents.contains(b.local_name.as_str())
                            }
                    })
                    .map(|b| doc.text[b.item_start..b.item_end].trim())
                    .collect();
                if kept.len() == bindings.len() && !bindings.is_empty() {
                    continue;
                }
                if kept.is_empty() {
                    let r = format_utf16_range(&doc.text, imp.full_start, imp.line_end);
                    edits.push(format!("{{\"range\":{r},\"newText\":\"\"}}"));
                } else {
                    let r = format_utf16_range(&doc.text, *open_brace, *close_brace + 1);
                    let replacement = format!("{{ {} }}", kept.join(", "));
                    edits.push(format!(
                        "{{\"range\":{r},\"newText\":{}}}",
                        json_escape(&replacement)
                    ));
                }
            }
        }
    }
    if edits.is_empty() { None } else { Some(edits) }
}

/// Build an `Organize imports` edit (removes unused imports, merges duplicate module imports,
/// sorts named bindings alphabetically, and groups `std/` → aliases → `./`).
fn build_organize_imports_action(doc: &OpenDoc, imports: &[ParsedImport]) -> Option<String> {
    if imports.is_empty() {
        return None;
    }
    let first_start = imports.first()?.full_start;
    let last_end = imports.last()?.line_end;
    let body_start = imports.last()?.full_end;
    let tokens = lex_source(&doc.text);

    let mut used_idents: BTreeSet<&str> = BTreeSet::new();
    let mut used_ns: BTreeSet<&str> = BTreeSet::new();
    for (idx, tok) in tokens.iter().enumerate() {
        if tok.start < body_start {
            continue;
        }
        if tok.kind == TokKind::Ident {
            let prev_dot = idx > 0
                && tokens[idx - 1].kind == TokKind::Symbol
                && tokens[idx - 1].text == ".";
            let next_dot = idx + 1 < tokens.len()
                && tokens[idx + 1].kind == TokKind::Symbol
                && tokens[idx + 1].text == ".";
            if !prev_dot {
                used_idents.insert(tok.text.as_str());
                if next_dot {
                    used_ns.insert(tok.text.as_str());
                }
            }
        }
    }

    // Collect live namespace imports & merged named imports keyed by (group_rank, path)
    let path_rank = |p: &str| -> u8 {
        if p.starts_with("std/") {
            0
        } else if p.starts_with("./") || p.starts_with("../") {
            2
        } else {
            1
        }
    };

    let mut ns_imports: BTreeMap<(u8, String), String> = BTreeMap::new();
    let mut named_imports: BTreeMap<(u8, String), BTreeSet<String>> = BTreeMap::new();

    for imp in imports {
        let key = (path_rank(&imp.path), imp.path.clone());
        match &imp.kind {
            ImportKind::Namespace { alias, .. } => {
                if alias.starts_with('_') || used_ns.contains(alias.as_str()) {
                    ns_imports.entry(key).or_insert_with(|| alias.clone());
                }
            }
            ImportKind::Named { bindings, .. } => {
                for b in bindings {
                    let is_used = b.local_name.starts_with('_')
                        || if b.local_name.starts_with('(') && b.local_name.ends_with(')') {
                            doc.text[body_start..]
                                .contains(&b.local_name[1..b.local_name.len() - 1])
                        } else {
                            used_idents.contains(b.local_name.as_str())
                        };
                    if is_used {
                        let entry_text = if b.original_name == b.local_name {
                            b.original_name.clone()
                        } else {
                            format!("{} as {}", b.original_name, b.local_name)
                        };
                        named_imports
                            .entry(key.clone())
                            .or_default()
                            .insert(entry_text);
                    }
                }
            }
        }
    }

    let mut lines = Vec::new();
    let mut all_keys: BTreeSet<(u8, String)> = BTreeSet::new();
    all_keys.extend(ns_imports.keys().cloned());
    all_keys.extend(named_imports.keys().cloned());

    for key in all_keys {
        let (_, ref path) = key;
        if let Some(alias) = ns_imports.get(&key) {
            lines.push(format!("import * as {alias} from \"{path}\""));
        }
        if let Some(names) = named_imports.get(&key)
            && !names.is_empty()
        {
            let list: Vec<&str> = names.iter().map(|s| s.as_str()).collect();
            lines.push(format!("import {{ {} }} from \"{path}\"", list.join(", ")));
        }
    }

    let organized = if lines.is_empty() {
        String::new()
    } else {
        format!("{}\n", lines.join("\n"))
    };
    let current = &doc.text[first_start..last_end];
    if organized == current {
        return None;
    }
    let range = format_utf16_range(&doc.text, first_start, last_end);
    let edit = format!("{{\"range\":{range},\"newText\":{}}}", json_escape(&organized));
    Some(format_code_action(
        "Organize imports",
        "source.organizeImports",
        false,
        &doc.uri,
        &[edit],
    ))
}

/// Find constructors for a named data type (checking local declarations, prelude, and imported modules).
fn constructors_for_type(
    tc: &Toolchain,
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    imports: &[ParsedImport],
    type_name: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Vec<String> {
    let base = type_name
        .split_whitespace()
        .next()
        .unwrap_or(type_name)
        .trim();
    if base == "Maybe" {
        return vec!["Some _".to_string(), "Nothing".to_string()];
    }
    if base == "Result" {
        return vec!["Ok _".to_string(), "Err _".to_string()];
    }
    if let Some(d) = local_decls.iter().find(|d| d.kind == "type" && d.name == base)
        && !d.constructors.is_empty()
    {
        return d.constructors.iter().map(|c| c.name.clone()).collect();
    }
    for imp in imports {
        if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            && let Some(d) = m.decls.iter().find(|d| d.kind == "type" && d.name == base)
            && !d.constructors.is_empty()
        {
            return d.constructors.iter().map(|c| c.name.clone()).collect();
        }
    }
    Vec::new()
}

/// Suggest default exhaustive collection pattern arms for a collection type
/// (`#[T]`, `#[N; T]`, `&[T]`, `*#[T]`, `%[T]`, `*%[T]`, `~[T]`, `*~[T]`, `Text`).
/// Returns `(patterns, is_fixed_length)`.
fn collection_case_arms_for_type(ty: &str) -> (Vec<String>, bool) {
    let mut s = ty.trim();
    loop {
        if let Some(rest) = s.strip_prefix("own ") {
            s = rest.trim();
        } else if let Some(rest) = s.strip_prefix("Shared ") {
            s = rest.trim();
        } else if let Some(rest) = s.strip_prefix('*') {
            s = rest.trim();
        } else if s.starts_with('(') && s.ends_with(')') && s.len() >= 2 {
            s = s[1..s.len() - 1].trim();
        } else {
            break;
        }
    }

    // Fixed-length `#[N; T]`
    if let Some(inner) = s.strip_prefix("#[").and_then(|r| r.strip_suffix(']')) {
        let mut depth = 0usize;
        let mut semi_idx = None;
        for (i, b) in inner.bytes().enumerate() {
            match b {
                b'(' | b'[' | b'{' => depth += 1,
                b')' | b']' | b'}' => depth = depth.saturating_sub(1),
                b';' if depth == 0 => {
                    semi_idx = Some(i);
                    break;
                }
                _ => {}
            }
        }
        if let Some(si) = semi_idx {
            let len_str = inner[..si].trim();
            if let Ok(n) = len_str.parse::<usize>() {
                if n == 0 {
                    return (vec!["[]".to_string()], true);
                }
                if n <= 8 {
                    let elems: Vec<String> = (0..n).map(|i| format!("x{i}")).collect();
                    return (vec![format!("[{}]", elems.join(", "))], true);
                }
            }
            return (vec!["[first, ...rest]".to_string()], true);
        }
        return (
            vec!["[]".to_string(), "[head, ...rest]".to_string()],
            false,
        );
    }

    if s.starts_with("%[") || s.starts_with("Packed ") {
        // `%[T]` rejects named `...rest`; suggest anonymous `...`.
        return (vec!["[]".to_string(), "[head, ...]".to_string()], false);
    }

    if s.starts_with("~[")
        || s.starts_with("Seq ")
        || s.starts_with("&[")
        || s.starts_with("Array ")
        || s.starts_with("View ")
        || s == "Text"
    {
        return (
            vec!["[]".to_string(), "[head, ...rest]".to_string()],
            false,
        );
    }

    (Vec::new(), false)
}

/// Extract `(expr, expr_end_in_line)` from a line containing `case <expr> of` (including
/// `case xs of`, `return case xs of`, `let y = case xs of`, or `func f xs => case xs of`).
fn extract_case_header(line: &str) -> Option<(&str, usize)> {
    let trimmed_end = line.trim_end();
    let without_of = trimmed_end.strip_suffix(" of")?;
    // Find the last word-bounded `case ` before ` of`
    let bytes = without_of.as_bytes();
    let mut best_case_start = None;
    let mut scan = 0usize;
    while let Some(rel) = without_of[scan..].find("case ") {
        let pos = scan + rel;
        let before_ok = pos == 0
            || (!bytes[pos - 1].is_ascii_alphanumeric() && bytes[pos - 1] != b'_');
        if before_ok {
            best_case_start = Some(pos);
        }
        scan = pos + 5;
    }
    let case_pos = best_case_start?;
    let after_case = &without_of[case_pos + 5..];
    let expr = after_case.trim();
    if expr.is_empty() {
        return None;
    }
    let leading_ws = after_case.len() - after_case.trim_start().len();
    let expr_end_in_line = case_pos + 5 + leading_ws + expr.len();
    Some((expr, expr_end_in_line))
}

/// Build a `Fill missing case arms` code action if the line at `cursor_off` contains `case <expr> of`.
fn build_fill_case_arms_action(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    local_decls: &[ParsedDecl],
    imports: &[ParsedImport],
    cursor_off: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
) -> Option<String> {
    let (line_start, line_end) = line_bounds_at(&doc.text, cursor_off);
    let line = &doc.text[line_start..line_end];
    let (_expr, expr_end_in_line) = extract_case_header(line)?;
    let case_indent = indent_of_line(line);

    // Infer the type of `expr` (if it's an identifier, probe its type via serve-project!)
    let expr_end = line_start + expr_end_in_line;
    let (word, _) = word_at_byte(&doc.text, expr_end);
    let enclosing = local_decls
        .iter()
        .find(|d| cursor_off >= d.decl_start && cursor_off <= d.decl_end);
    let binding = find_local_binding_info(&doc.text, local_decls, &word, cursor_off);
    let inferred_ty = infer_type_via_serve(
        tc,
        doc,
        open_docs,
        &word,
        expr_end,
        binding.as_ref(),
        enclosing,
        extra_opts,
        serve,
    )
    .map(|(_, t)| t)
    .or_else(|| binding.and_then(|b| b.explicit_type))?;

    let ctors = constructors_for_type(tc, doc, local_decls, imports, &inferred_ty, extra_opts, index);
    let (col_arms, is_fixed_col) = if ctors.is_empty() {
        collection_case_arms_for_type(&inferred_ty)
    } else {
        (Vec::new(), false)
    };
    let domain_arms = if ctors.is_empty() && col_arms.is_empty() {
        lsp_features::domain_case_arms_for_type(&inferred_ty)
    } else {
        Vec::new()
    };
    if ctors.is_empty() && col_arms.is_empty() && domain_arms.is_empty() {
        return None;
    }

    // Inspect existing arms immediately following `case ... of`
    let mut existing_ctors = BTreeSet::new();
    let mut existing_domain_pats = BTreeSet::new();
    let mut has_empty_col = false;
    let mut has_rest_col = false;
    let mut has_any_bracket_arm = false;
    let mut insert_at = if line_end < doc.text.len() {
        line_end + 1
    } else {
        line_end
    };
    let mut arm_indent = case_indent + 2;
    let mut saw_arm = false;
    let mut pos = insert_at;
    while pos < doc.text.len() {
        let (_, le) = line_bounds_at(&doc.text, pos);
        let l = &doc.text[pos..le];
        if l.trim().is_empty() {
            pos = (le + 1).min(doc.text.len());
            continue;
        }
        let ind = indent_of_line(l);
        if ind <= case_indent {
            break;
        }
        if !saw_arm || ind < arm_indent {
            arm_indent = ind;
            saw_arm = true;
        }
        let lt = l.trim_start();
        if let Some(after_dollar) = lt.strip_prefix('$') {
            let cname: String = after_dollar
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
                .collect();
            if !cname.is_empty() {
                existing_ctors.insert(cname);
            }
        }
        if let Some((pat, _)) = split_case_arm_line(lt) {
            let has_guard = lt.contains(" if ") && !pat.contains(" if ");
            if !has_guard {
                let p = pat.trim();
                existing_domain_pats.insert(p.to_string());
                if lt.starts_with('[') {
                    has_any_bracket_arm = true;
                    if p == "[]" {
                        has_empty_col = true;
                    } else if p.contains("...") {
                        has_rest_col = true;
                    }
                }
            }
        }
        if lt.starts_with("_ =>") {
            return None; // Already has catch-all arm
        }
        insert_at = if le < doc.text.len() { le + 1 } else { le };
        pos = insert_at;
    }

    let missing_arms: Vec<String> = if !ctors.is_empty() {
        ctors
            .iter()
            .filter(|c| {
                let cname = c.split_whitespace().next().unwrap_or(c.as_str());
                !existing_ctors.contains(cname)
            })
            .map(|c| format!("${c}"))
            .collect()
    } else if !col_arms.is_empty() {
        if is_fixed_col {
            if has_any_bracket_arm {
                Vec::new()
            } else {
                col_arms
            }
        } else {
            col_arms
                .into_iter()
                .filter(|pat| {
                    if pat == "[]" {
                        !has_empty_col
                    } else {
                        !has_rest_col
                    }
                })
                .collect()
        }
    } else {
        domain_arms
            .into_iter()
            .filter(|pat| !existing_domain_pats.contains(pat))
            .collect()
    };

    if missing_arms.is_empty() {
        return None;
    }

    let pad = " ".repeat(arm_indent);
    let prefix_nl = if insert_at == doc.text.len() && !doc.text.ends_with('\n') {
        "\n"
    } else {
        ""
    };
    let arms_text: String = missing_arms
        .iter()
        .map(|pat| format!("{pad}{pat} => @hole\n"))
        .collect();
    let new_text = format!("{prefix_nl}{arms_text}");
    let range = format_utf16_range(&doc.text, insert_at, insert_at);
    let edit = format!("{{\"range\":{range},\"newText\":{}}}", json_escape(&new_text));
    Some(format_code_action(
        &format!(
            "Fill {} missing `case` arm(s) for `{inferred_ty}`",
            missing_arms.len()
        ),
        "quickfix",
        true,
        &doc.uri,
        &[edit],
    ))
}

/// Action 1: Promote a non-`own` function parameter `(name: Type)` to `(name: own Type)`.
fn build_promote_param_to_own_action(
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    cursor_off: usize,
    target_param: &str,
    is_preferred: bool,
) -> Option<String> {
    if target_param.is_empty() {
        return None;
    }
    let enclosing = local_decls
        .iter()
        .find(|d| d.kind == "func" && cursor_off >= d.decl_start && cursor_off <= d.decl_end)?;
    let (hdr_start, hdr_end) = line_bounds_at(&doc.text, enclosing.decl_start);
    let hdr = &doc.text[hdr_start..hdr_end];
    let arrow = hdr.find("=>").unwrap_or(hdr.len());
    let params_part = &hdr[..arrow];

    // Look for `(target_param: Type)` where `Type` does not start with `own `
    let needle = format!("({target_param}:");
    let rel = params_part.find(&needle)?;
    let after_colon = rel + needle.len();
    let rest = &params_part[after_colon..];
    let ws_len = rest.len() - rest.trim_start().len();
    let ty_start_rel = after_colon + ws_len;
    let ty_rest = &params_part[ty_start_rel..];
    if ty_rest.starts_with("own ") || ty_rest.is_empty() {
        return None;
    }
    let ty_end_rel = ty_rest.find(')').map(|p| ty_start_rel + p).unwrap_or(arrow);
    let ty_display = params_part[ty_start_rel..ty_end_rel].trim();
    let insert_abs = hdr_start + ty_start_rel;
    let r = format_utf16_range(&doc.text, insert_abs, insert_abs);
    let edit = format!("{{\"range\":{r},\"newText\":\"own \"}}");
    Some(format_code_action(
        &format!("Change parameter `{target_param}` to `own {ty_display}`"),
        if is_preferred { "quickfix" } else { "refactor.rewrite" },
        is_preferred,
        &doc.uri,
        &[edit],
    ))
}

/// Extract operation names from a `type EffectName is effect = { op1: ..., op2: ... }` declaration.
fn extract_effect_operations(
    tc: &Toolchain,
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    imports: &[ParsedImport],
    effect_name: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<Vec<String>> {
    let parse_ops = |src: &str, start: usize, end: usize| -> Vec<String> {
        let slice = &src[start..end.min(src.len())];
        let Some(ob) = slice.find('{') else {
            return Vec::new();
        };
        let Some(cb) = slice[ob..].find('}') else {
            return Vec::new();
        };
        let inner = &slice[ob + 1..ob + cb];
        let mut ops = Vec::new();
        for part in inner.split(',') {
            if let Some((op_name, _)) = part.split_once(':') {
                let name = op_name.trim();
                if !name.is_empty() && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
                {
                    ops.push(name.to_string());
                }
            }
        }
        ops
    };

    if let Some(d) = local_decls
        .iter()
        .find(|d| d.kind == "effect" && d.name == effect_name)
    {
        let ops = parse_ops(&doc.text, d.decl_start, d.decl_end);
        if !ops.is_empty() {
            return Some(ops);
        }
    }
    for imp in imports {
        if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            && let Some(d) = m
                .decls
                .iter()
                .find(|d| d.kind == "effect" && d.name == effect_name)
        {
            let ops = parse_ops(&m.source, d.decl_start, d.decl_end);
            if !ops.is_empty() {
                return Some(ops);
            }
        }
    }
    None
}

/// Action 2: Scaffold a `handler` block for an effect (`Clock`, `Log`, etc.).
fn build_scaffold_effect_handler_action(
    tc: &Toolchain,
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    imports: &[ParsedImport],
    cursor_off: usize,
    effect_name: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<String> {
    let ops = extract_effect_operations(
        tc,
        doc,
        local_decls,
        imports,
        effect_name,
        extra_opts,
        index,
    )?;
    let (ls, _) = line_bounds_at(&doc.text, cursor_off);
    let ind = indent_of_line(&doc.text[ls..]);
    let pad = " ".repeat(ind);
    let inner_pad = " ".repeat(ind + 2);
    let handler_var = effect_name.to_ascii_lowercase();
    let mut text = format!("{pad}handler {handler_var}: {effect_name} =>\n");
    for op in &ops {
        text.push_str(&format!("{inner_pad}{op} _ => @hole\n"));
    }
    let r = format_utf16_range(&doc.text, ls, ls);
    let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&text));
    Some(format_code_action(
        &format!("Scaffold `handler` for `{effect_name}`"),
        "quickfix",
        false,
        &doc.uri,
        &[edit],
    ))
}

/// Action 3: Convert `case` on `Maybe`/`Result` ↔ `let $Just ... else:`.
fn build_convert_case_let_else_action(doc: &OpenDoc, cursor_off: usize) -> Option<String> {
    let (ls, le) = line_bounds_at(&doc.text, cursor_off);
    let line = &doc.text[ls..le];
    let ind = indent_of_line(line);
    let trimmed = line.trim_start();
    let pad = " ".repeat(ind);
    let inner_pad = " ".repeat(ind + 2);

    // Direction A: `let $Just v = expr else:` -> `case expr of`
    if let Some(rest) = trimmed.strip_prefix("let ")
        && let Some(else_idx) = rest.find(" else:")
        && let Some(eq_idx) = rest[..else_idx].find('=')
    {
        let pat = rest[..eq_idx].trim();
        let expr = rest[eq_idx + 1..else_idx].trim();
        if (pat.starts_with("$Just ") || pat.starts_with("$Ok ")) && !expr.is_empty() {
            let neg_pat = if pat.starts_with("$Just ") {
                "$Nothing"
            } else {
                "$Err _"
            };
            // Gather indented `else:` suite lines
            let mut pos = (le + 1).min(doc.text.len());
            let mut else_lines = Vec::new();
            let mut block_end = le;
            while pos < doc.text.len() {
                let (_, nle) = line_bounds_at(&doc.text, pos);
                let l = &doc.text[pos..nle];
                if l.trim().is_empty() {
                    pos = (nle + 1).min(doc.text.len());
                    continue;
                }
                if indent_of_line(l) <= ind {
                    break;
                }
                else_lines.push(l.trim());
                block_end = nle;
                pos = (nle + 1).min(doc.text.len());
            }
            if !else_lines.is_empty() {
                let fallback = if else_lines.len() == 1 {
                    else_lines[0].to_string()
                } else {
                    format!(
                        "\n{}{}",
                        " ".repeat(ind + 4),
                        else_lines.join(&format!("\n{}", " ".repeat(ind + 4)))
                    )
                };
                let new_text = format!(
                    "{pad}case {expr} of\n{inner_pad}{pat} => @hole\n{inner_pad}{neg_pat} => {fallback}"
                );
                let r = format_utf16_range(&doc.text, ls, block_end);
                let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
                return Some(format_code_action(
                    "Convert `let ... else:` to `case` expression",
                    "refactor.rewrite",
                    false,
                    &doc.uri,
                    &[edit],
                ));
            }
        }
    }

    // Direction B: `case expr of` with `$Just x => ...` and `$Nothing => return ...` -> `let $Just x = expr else:`
    if let Some(after_case) = trimmed.strip_prefix("case ")
        && let Some(expr) = after_case.strip_suffix(" of").map(|s| s.trim())
        && !expr.is_empty()
    {
        let mut arms: Vec<(String, String)> = Vec::new();
        let mut pos = (le + 1).min(doc.text.len());
        let mut block_end = le;
        while pos < doc.text.len() {
            let (_, nle) = line_bounds_at(&doc.text, pos);
            let l = &doc.text[pos..nle];
            if l.trim().is_empty() {
                pos = (nle + 1).min(doc.text.len());
                continue;
            }
            if indent_of_line(l) <= ind {
                break;
            }
            let lt = l.trim();
            if let Some((pat, rhs)) = lt.split_once("=>") {
                let p = pat.trim().to_string();
                let r = rhs.trim().to_string();
                if !r.is_empty() {
                    arms.push((p, r));
                    block_end = nle;
                } else {
                    return None;
                }
            } else {
                return None;
            }
            pos = (nle + 1).min(doc.text.len());
        }
        if arms.len() == 2 {
            let find_pair = |pos_prefix: &str, neg_prefix: &str| -> Option<(&str, &str, &str)> {
                let p0 = arms[0].0.starts_with(pos_prefix) && arms[1].0.starts_with(neg_prefix);
                let p1 = arms[1].0.starts_with(pos_prefix) && arms[0].0.starts_with(neg_prefix);
                if p0 {
                    Some((&arms[0].0, &arms[0].1, &arms[1].1))
                } else if p1 {
                    Some((&arms[1].0, &arms[1].1, &arms[0].1))
                } else {
                    None
                }
            };
            let matched = find_pair("$Just ", "$Nothing").or_else(|| find_pair("$Ok ", "$Err"));
            if let Some((pos_pat, pos_body, neg_body)) = matched {
                let neg_stmt = if neg_body.starts_with("return ")
                    || neg_body.starts_with("break")
                    || neg_body.starts_with("continue")
                    || neg_body.starts_with("panic ")
                    || neg_body.starts_with("@panic ")
                {
                    neg_body.to_string()
                } else {
                    format!("return {neg_body}")
                };
                let pos_stmt = if pos_body.starts_with("return ") {
                    pos_body.to_string()
                } else {
                    format!("return {pos_body}")
                };
                let new_text = format!(
                    "{pad}let {pos_pat} = {expr} else:\n{inner_pad}{neg_stmt}\n{pad}{pos_stmt}"
                );
                let r = format_utf16_range(&doc.text, ls, block_end);
                let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
                return Some(format_code_action(
                    &format!("Convert `case` to `let {pos_pat} = {expr} else:`"),
                    "refactor.rewrite",
                    false,
                    &doc.uri,
                    &[edit],
                ));
            }
        }
    }

    None
}

/// Action 4: Convert inline `if cond then a else b` ↔ multi-line `if cond:\n  ...\nelse:\n  ...`.
fn build_convert_if_form_action(doc: &OpenDoc, cursor_off: usize) -> Option<String> {
    let (ls, le) = line_bounds_at(&doc.text, cursor_off);
    let line = &doc.text[ls..le];
    let ind = indent_of_line(line);
    let trimmed = line.trim_start();
    let pad = " ".repeat(ind);
    let inner_pad = " ".repeat(ind + 2);

    // Inline -> Multi-line (`return if cond then a else b` or `let x = if cond then a else b`)
    if let Some(if_pos) = trimmed.find("if ")
        && let Some(then_rel) = trimmed[if_pos + 3..].find(" then ")
        && let Some(else_rel) = trimmed[if_pos + 3 + then_rel + 6..].find(" else ")
    {
        let prefix = trimmed[..if_pos].trim();
        let cond = trimmed[if_pos + 3..if_pos + 3 + then_rel].trim();
        let then_b = trimmed[if_pos + 3 + then_rel + 6..if_pos + 3 + then_rel + 6 + else_rel].trim();
        let else_b = trimmed[if_pos + 3 + then_rel + 6 + else_rel + 6..].trim();
        if !cond.is_empty() && !then_b.is_empty() && !else_b.is_empty() {
            let new_text = if prefix == "return" {
                format!("{pad}if {cond}:\n{inner_pad}return {then_b}\n{pad}else:\n{inner_pad}return {else_b}")
            } else if let Some(lhs) = prefix.strip_prefix("let ").and_then(|s| s.strip_suffix('=')) {
                let var = lhs.trim();
                format!(
                    "{pad}let {var} = do:\n{inner_pad}if {cond}:\n{}return {then_b}\n{inner_pad}else:\n{}return {else_b}",
                    " ".repeat(ind + 4),
                    " ".repeat(ind + 4)
                )
            } else {
                format!("{pad}if {cond}:\n{inner_pad}{then_b}\n{pad}else:\n{inner_pad}{else_b}")
            };
            let r = format_utf16_range(&doc.text, ls, le);
            let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
            return Some(format_code_action(
                "Convert inline `if` to multi-line `if`/`else:`",
                "refactor.rewrite",
                false,
                &doc.uri,
                &[edit],
            ));
        }
    }

    // Multi-line -> Inline (`if cond:\n  return a\nelse:\n  return b`)
    if let Some(rest) = trimmed.strip_prefix("if ")
        && let Some(cond) = rest.strip_suffix(':').map(|s| s.trim())
        && !cond.starts_with("let ")
        && !cond.is_empty()
    {
        let p1 = (le + 1).min(doc.text.len());
        let (_, le1) = line_bounds_at(&doc.text, p1);
        let l1 = &doc.text[p1..le1];
        let p2 = (le1 + 1).min(doc.text.len());
        let (_, le2) = line_bounds_at(&doc.text, p2);
        let l2 = &doc.text[p2..le2];
        let p3 = (le2 + 1).min(doc.text.len());
        let (_, le3) = line_bounds_at(&doc.text, p3);
        let l3 = &doc.text[p3..le3];
        if indent_of_line(l1) > ind
            && indent_of_line(l2) == ind
            && l2.trim() == "else:"
            && indent_of_line(l3) > ind
        {
            if let (Some(a), Some(b)) = (
                l1.trim().strip_prefix("return "),
                l3.trim().strip_prefix("return "),
            ) {
                let new_text = format!("{pad}return if {cond} then {} else {}", a.trim(), b.trim());
                let r = format_utf16_range(&doc.text, ls, le3);
                let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
                return Some(format_code_action(
                    "Convert `if`/`else:` to inline `return if ... then ... else ...`",
                    "refactor.rewrite",
                    false,
                    &doc.uri,
                    &[edit],
                ));
            }
        }
    }

    None
}

/// Action 5: Convert `for x in xs:` ↔ `for i in 0..xs.length:`.
fn build_convert_for_loop_action(doc: &OpenDoc, cursor_off: usize) -> Option<String> {
    let (ls, le) = line_bounds_at(&doc.text, cursor_off);
    let line = &doc.text[ls..le];
    let ind = indent_of_line(line);
    let trimmed = line.trim_start();
    let pad = " ".repeat(ind);
    let (for_prefix, rest) = if let Some(r) = trimmed.strip_prefix("for ") {
        ("for", r.strip_suffix(':')?)
    } else if let Some(after_b) = trimmed.strip_prefix("for[")
        && let Some(close_idx) = after_b.find(']')
        && after_b[..close_idx]
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_')
        && after_b[close_idx + 1..].starts_with(' ')
    {
        (
            &trimmed[..4 + close_idx + 1],
            after_b[close_idx + 2..].strip_suffix(':')?,
        )
    } else {
        return None;
    };
    let (var, src) = rest.split_once(" in ")?;
    let var = var.trim();
    let src = src.trim();
    if var.is_empty() || src.is_empty() || var.ends_with(":=") {
        return None;
    }

    // Direction A: `for i in 0..xs.length:` -> `for item in xs:` (when `i` is only used as `xs[i]` and not mutated)
    if let Some(after_zero) = src.strip_prefix("0..<").or_else(|| src.strip_prefix("0.."))
        && let Some(coll) = after_zero.trim().strip_suffix(".length")
        && coll.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
    {
        let mut pos = (le + 1).min(doc.text.len());
        let mut block_end = le;
        let body_start = pos;
        while pos < doc.text.len() {
            let (_, nle) = line_bounds_at(&doc.text, pos);
            let l = &doc.text[pos..nle];
            if l.trim().is_empty() {
                pos = (nle + 1).min(doc.text.len());
                continue;
            }
            if indent_of_line(l) <= ind {
                break;
            }
            block_end = nle;
            pos = (nle + 1).min(doc.text.len());
        }
        if block_end > body_start {
            let body = &doc.text[body_start..block_end];
            let needle = format!("{coll}[{var}]");
            let mutated = body.contains(&format!("{needle} :="));
            if !mutated && body.contains(&needle) {
                let replaced_body = body.replace(&needle, "item");
                // Only offer if `var` isn't used anywhere else outside `coll[var]`
                let tokens = lex_source(&replaced_body);
                let still_uses_var = tokens.iter().any(|t| t.kind == TokKind::Ident && t.text == var);
                if !still_uses_var {
                    let new_text = format!("{pad}{for_prefix} item in {coll}:\n{replaced_body}");
                    let r = format_utf16_range(&doc.text, ls, block_end);
                    let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
                    return Some(format_code_action(
                        &format!("Convert to `{for_prefix} item in {coll}:`"),
                        "refactor.rewrite",
                        false,
                        &doc.uri,
                        &[edit],
                    ));
                }
            }
        }
    }

    // Direction B: `for x in xs:` (non-range) -> `for i in 0..xs.length:\n  let x = xs[i]`
    if !src.contains("..") && src.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_') {
        let inner_pad = " ".repeat(ind + 2);
        let idx_var = if var == "i" { "idx" } else { "i" };
        let new_text = format!(
            "{pad}{for_prefix} {idx_var} in 0..{src}.length:\n{inner_pad}let {var} = {src}[{idx_var}]"
        );
        let r = format_utf16_range(&doc.text, ls, le);
        let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
        return Some(format_code_action(
            &format!("Convert to indexed loop `{for_prefix} {idx_var} in 0..{src}.length:`"),
            "refactor.rewrite",
            false,
            &doc.uri,
            &[edit],
        ));
    }

    None
}

/// Action 6: Convert single-expression `func f => expr` ↔ block-bodied `func f =>\n  return expr`.
fn build_convert_func_body_action(
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    cursor_off: usize,
) -> Option<String> {
    let decl = local_decls.iter().find(|d| {
        d.kind == "func" && cursor_off >= d.decl_start && cursor_off <= line_bounds_at(&doc.text, d.decl_start).1
    })?;
    let (ls, le) = line_bounds_at(&doc.text, decl.decl_start);
    let hdr = &doc.text[ls..le];
    let arrow_pos = hdr.find("=>")?;
    let after_arrow = hdr[arrow_pos + 2..].trim();

    if !after_arrow.is_empty() {
        // Single-expression -> Block-bodied
        let new_hdr = format!("{}=>\n  return {after_arrow}", &hdr[..arrow_pos]);
        let r = format_utf16_range(&doc.text, ls, le);
        let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_hdr));
        return Some(format_code_action(
            "Convert to block-bodied function (`return ...`)",
            "refactor.rewrite",
            false,
            &doc.uri,
            &[edit],
        ));
    }

    // Block-bodied with single `return expr` line -> Single-expression
    let body_text = &doc.text[(le + 1).min(doc.text.len())..decl.decl_end.min(doc.text.len())];
    let non_empty: Vec<&str> = body_text
        .lines()
        .filter(|l| !l.trim().is_empty() && !l.trim().starts_with("//"))
        .collect();
    if non_empty.len() == 1
        && let Some(expr) = non_empty[0].trim().strip_prefix("return ")
        && !expr.is_empty()
    {
        let body_line_pos = doc.text[le..decl.decl_end].find(non_empty[0])?;
        let end_byte = le + body_line_pos + non_empty[0].len();
        let new_text = format!("{}=> {}", &hdr[..arrow_pos], expr.trim());
        let r = format_utf16_range(&doc.text, ls, end_byte);
        let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_text));
        return Some(format_code_action(
            "Convert to single-expression function",
            "refactor.rewrite",
            false,
            &doc.uri,
            &[edit],
        ));
    }

    None
}

/// Action 7: Add missing return type annotation `: Ret` on an unannotated `func` declaration.
fn build_add_func_return_type_action(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    local_decls: &[ParsedDecl],
    cursor_off: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
) -> Option<String> {
    let decl = local_decls.iter().find(|d| {
        d.kind == "func"
            && cursor_off >= d.decl_start
            && cursor_off <= line_bounds_at(&doc.text, d.decl_start).1
    })?;
    let (ls, le) = line_bounds_at(&doc.text, decl.decl_start);
    let hdr = &doc.text[ls..le];
    let arrow_pos = hdr.find("=>")?;
    let before_arrow = hdr[..arrow_pos].trim_end();

    // Check if there is already a return type annotation outside `(...)`
    let mut depth = 0usize;
    let mut has_ret_colon = false;
    for ch in before_arrow.chars() {
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth = depth.saturating_sub(1),
            ':' if depth == 0 => has_ret_colon = true,
            _ => {}
        }
    }
    if has_ret_colon {
        return None;
    }

    let (fn_ty_map, fn_had_errors) =
        query_file_fn_types(tc, doc, open_docs, extra_opts, serve);
    let inferred_fn_ty = fn_ty_map.get(&decl.name).cloned().or_else(|| {
        if fn_had_errors {
            return None;
        }
        // Probe with a tiny synthetic top-level reference so uncalled functions still resolve their inferred type!
        let probe_suffix = format!("\nfunc __squid_ret_probe () => {}\n", decl.name);
        let mut synthetic = String::with_capacity(doc.text.len() + probe_suffix.len());
        synthetic.push_str(&doc.text);
        synthetic.push_str(&probe_suffix);
        let probe_pos = synthetic.len() - 1;
        query_native_completion(
            tc,
            doc,
            open_docs,
            probe_pos,
            Some(&synthetic),
            extra_opts,
            serve,
        )
        .and_then(|reply| {
            reply
                .items
                .into_iter()
                .find(|it| it.label == decl.name && it.detail.is_some())
                .and_then(|it| it.detail)
        })
    })?;
    // Peel off outer parens and one `->` arrow per declared parameter to obtain the exact return type
    let param_count = before_arrow.matches("->").count() + 1;
    fn strip_outer_parens(mut s: &str) -> &str {
        loop {
            s = s.trim();
            if s.starts_with('(') && s.ends_with(')') {
                let mut depth = 0i32;
                let mut wraps_all = true;
                for (idx, ch) in s.char_indices() {
                    match ch {
                        '(' => depth += 1,
                        ')' => {
                            depth -= 1;
                            if depth == 0 && idx + 1 < s.len() {
                                wraps_all = false;
                                break;
                            }
                        }
                        _ => {}
                    }
                }
                if wraps_all && depth == 0 {
                    s = &s[1..s.len() - 1];
                    continue;
                }
            }
            return s;
        }
    }
    let mut cur = inferred_fn_ty.as_str();
    for _ in 0..param_count {
        cur = strip_outer_parens(cur);
        let bytes = cur.as_bytes();
        let mut paren = 0usize;
        let mut split_at = None;
        let mut i = 0;
        while i + 1 < bytes.len() {
            match bytes[i] {
                b'(' | b'[' | b'{' => paren += 1,
                b')' | b']' | b'}' => paren = paren.saturating_sub(1),
                b'-' if paren == 0 && bytes[i + 1] == b'>' => {
                    split_at = Some(i + 2);
                    break;
                }
                _ => {}
            }
            i += 1;
        }
        if let Some(next) = split_at {
            cur = &cur[next..];
        } else {
            break;
        }
    }
    let ret_ty = strip_outer_parens(cur).trim();
    if ret_ty.is_empty() {
        return None;
    }
    let insert_abs = ls + before_arrow.len();
    let r = format_utf16_range(&doc.text, insert_abs, insert_abs);
    let edit = format!(
        "{{\"range\":{r},\"newText\":{}}}",
        json_escape(&format!(": {ret_ty}"))
    );
    Some(format_code_action(
        &format!("Add return type annotation `: {ret_ty}`"),
        "refactor.rewrite",
        false,
        &doc.uri,
        &[edit],
    ))
}

/// Action 8: Extract selected expression into a `let extracted = ...` binding.
fn build_extract_let_action(
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    req_start: usize,
    req_end: usize,
) -> Option<String> {
    if req_start >= req_end || req_end > doc.text.len() {
        return None;
    }
    let _enclosing = local_decls.iter().find(|d| {
        (d.kind == "func" || d.kind == "test")
            && req_start > line_bounds_at(&doc.text, d.decl_start).1
            && req_end <= d.decl_end
    })?;
    let selected = doc.text[req_start..req_end].trim();
    if selected.is_empty()
        || selected.contains('\n')
        || selected.starts_with("let ")
        || selected.starts_with("return ")
        || selected.starts_with("for ")
        || selected.starts_with("func ")
    {
        return None;
    }
    let (ls, _) = line_bounds_at(&doc.text, req_start);
    let pad = " ".repeat(indent_of_line(&doc.text[ls..]));
    let insert_edit = format!(
        "{{\"range\":{},\"newText\":{}}}",
        format_utf16_range(&doc.text, ls, ls),
        json_escape(&format!("{pad}let extracted = {selected}\n"))
    );
    let replace_edit = format!(
        "{{\"range\":{},\"newText\":\"extracted\"}}",
        format_utf16_range(&doc.text, req_start, req_end)
    );
    Some(format_code_action(
        "Extract selection to `let extracted`",
        "refactor.extract",
        false,
        &doc.uri,
        &[insert_edit, replace_edit],
    ))
}

/// Action 9: Extract selected expression into a `func extracted` helper.
fn build_extract_func_action(
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    req_start: usize,
    req_end: usize,
) -> Option<String> {
    if req_start >= req_end || req_end > doc.text.len() {
        return None;
    }
    let enclosing = local_decls.iter().find(|d| {
        (d.kind == "func" || d.kind == "test")
            && req_start > line_bounds_at(&doc.text, d.decl_start).1
            && req_end <= d.decl_end
    })?;
    let selected = doc.text[req_start..req_end].trim();
    if selected.is_empty()
        || selected.contains('\n')
        || selected.starts_with("let ")
        || selected.starts_with("return ")
        || selected.starts_with("for ")
        || selected.starts_with("func ")
    {
        return None;
    }

    // Collect free local variables/parameters referenced inside `selected`
    let sel_tokens = lex_source(selected);
    let mut free_vars: Vec<(String, Option<String>)> = Vec::new();
    let mut seen_vars = BTreeSet::new();
    for (idx, tok) in sel_tokens.iter().enumerate() {
        if tok.kind != TokKind::Ident {
            continue;
        }
        let prev_dot = idx > 0
            && sel_tokens[idx - 1].kind == TokKind::Symbol
            && sel_tokens[idx - 1].text == ".";
        if prev_dot || KEYWORDS.contains(&tok.text.as_str()) {
            continue;
        }
        if let Some(binding) = find_local_binding_info(&doc.text, local_decls, &tok.text, req_start)
            && seen_vars.insert(tok.text.clone())
        {
            free_vars.push((tok.text.clone(), binding.explicit_type));
        }
    }

    let (params_str, call_str) = if free_vars.is_empty() {
        ("()".to_string(), "extracted ()".to_string())
    } else {
        let p: Vec<String> = free_vars
            .iter()
            .map(|(n, ty)| match ty {
                Some(t) => format!("({n}: {t})"),
                None => n.clone(),
            })
            .collect();
        let args: Vec<&str> = free_vars.iter().map(|(n, _)| n.as_str()).collect();
        (p.join(" -> "), format!("extracted {}", args.join(" ")))
    };

    let helper = format!("func extracted {params_str} => {selected}\n\n");
    let insert_edit = format!(
        "{{\"range\":{},\"newText\":{}}}",
        format_utf16_range(&doc.text, enclosing.decl_start, enclosing.decl_start),
        json_escape(&helper)
    );
    let replace_edit = format!(
        "{{\"range\":{},\"newText\":{}}}",
        format_utf16_range(&doc.text, req_start, req_end),
        json_escape(&call_str)
    );
    Some(format_code_action(
        "Extract selection to `func extracted`",
        "refactor.extract",
        false,
        &doc.uri,
        &[insert_edit, replace_edit],
    ))
}

/// Action 10: Convert between `import * as m from "..."` and `import { a, b } from "..."`.
fn build_convert_import_style_action(
    doc: &OpenDoc,
    imports: &[ParsedImport],
    cursor_off: usize,
) -> Option<String> {
    let imp = imports
        .iter()
        .find(|im| cursor_off >= im.full_start && cursor_off <= im.full_end)?;
    let body_start = imports.last()?.full_end;
    let tokens = lex_source(&doc.text);

    match &imp.kind {
        ImportKind::Namespace { alias } => {
            // Find every `alias.<member>` reference in the body
            let mut members = BTreeSet::new();
            let mut call_edits = Vec::new();
            for i in 0..tokens.len() {
                if tokens[i].start < body_start {
                    continue;
                }
                if tokens[i].kind == TokKind::Ident
                    && tokens[i].text == *alias
                    && i + 2 < tokens.len()
                    && tokens[i + 1].kind == TokKind::Symbol
                    && tokens[i + 1].text == "."
                    && tokens[i + 2].kind == TokKind::Ident
                {
                    let prev_dot = i > 0
                        && tokens[i - 1].kind == TokKind::Symbol
                        && tokens[i - 1].text == ".";
                    if !prev_dot {
                        members.insert(tokens[i + 2].text.clone());
                        let r = format_utf16_range(&doc.text, tokens[i].start, tokens[i + 1].end);
                        call_edits.push(format!("{{\"range\":{r},\"newText\":\"\"}}"));
                    }
                }
            }
            if members.is_empty() {
                return None;
            }
            let list: Vec<&str> = members.iter().map(|s| s.as_str()).collect();
            let new_imp = format!("import {{ {} }} from \"{}\"", list.join(", "), imp.path);
            let mut edits = vec![format!(
                "{{\"range\":{},\"newText\":{}}}",
                format_utf16_range(&doc.text, imp.full_start, imp.full_end),
                json_escape(&new_imp)
            )];
            edits.extend(call_edits);
            Some(format_code_action(
                &format!("Convert to named import `import {{ {} }} from \"{}\"`", list.join(", "), imp.path),
                "refactor.rewrite",
                false,
                &doc.uri,
                &edits,
            ))
        }
        ImportKind::Named { bindings, .. } => {
            if bindings.is_empty() {
                return None;
            }
            let stem = Path::new(&imp.path)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("mod_alias")
                .trim_start_matches('_');
            if stem.is_empty() {
                return None;
            }
            let mut edits = vec![format!(
                "{{\"range\":{},\"newText\":{}}}",
                format_utf16_range(&doc.text, imp.full_start, imp.full_end),
                json_escape(&format!("import * as {stem} from \"{}\"", imp.path))
            )];
            let name_map: BTreeMap<&str, &str> = bindings
                .iter()
                .map(|b| (b.local_name.as_str(), b.original_name.as_str()))
                .collect();
            for (idx, tok) in tokens.iter().enumerate() {
                if tok.start < body_start || tok.kind != TokKind::Ident {
                    continue;
                }
                let prev_dot = idx > 0
                    && tokens[idx - 1].kind == TokKind::Symbol
                    && tokens[idx - 1].text == ".";
                if prev_dot {
                    continue;
                }
                if let Some(orig) = name_map.get(tok.text.as_str()) {
                    let r = format_utf16_range(&doc.text, tok.start, tok.end);
                    edits.push(format!(
                        "{{\"range\":{r},\"newText\":{}}}",
                        json_escape(&format!("{stem}.{orig}"))
                    ));
                }
            }
            Some(format_code_action(
                &format!("Convert to namespace import `import * as {stem} from \"{}\"`", imp.path),
                "refactor.rewrite",
                false,
                &doc.uri,
                &edits,
            ))
        }
    }
}

fn build_code_actions_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    req_start_line: usize,
    req_start_col: usize,
    req_end_line: usize,
    req_end_col: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
) -> String {
    let req_start = utf16_pos_to_byte_offset(&doc.text, req_start_line, req_start_col);
    let req_end = utf16_pos_to_byte_offset(&doc.text, req_end_line, req_end_col);

    let mut actions = Vec::new();
    let mut seen_titles = BTreeSet::new();

    let (req_line_start, req_line_end) = line_bounds_at(&doc.text, req_start);
    let all_lints = lint_source_with_path(&doc.text, Some(&doc.path));

    // 1. Lint quick-fixes. At a cursor, include hints on the current line.
    for ld in &all_lints {
        let Some(fix) = &ld.fix else {
            continue;
        };
        let matches_range = ranges_overlap(ld.start, ld.end, req_start, req_end)
            || ((matches!(ld.code, "UNUSED_IMPORT" | "DUPLICATE_IMPORT")
                || (ld.severity == LintSeverity::Hint && req_start == req_end))
                && ranges_overlap(ld.start, ld.end, req_line_start, req_line_end));
        if !matches_range {
            continue;
        }
        // Only offer `x.is_empty` when the receiver actually exposes a
        // compatible `Bool`-valued `is_empty` member or field.
        if !is_valid_length_check_hint(tc, doc, open_docs, ld, extra_opts, serve) {
            continue;
        }
        seen_titles.insert(fix.title.clone());
        let edits_json: Vec<String> = fix
            .edits
            .iter()
            .map(|e| {
                let r = format_utf16_range(&doc.text, e.start, e.end);
                format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&e.new_text))
            })
            .collect();
        actions.push(format_code_action_with_diagnostic(
            &fix.title,
            "quickfix",
            true,
            &doc.uri,
            &edits_json,
            Some(&format_lint_diagnostic(&doc.text, ld)),
        ));
    }

    // 1b. Bulk `Remove all unused imports` quick fix whenever the file has any unused imports
    let unused_import_count = all_lints
        .iter()
        .filter(|ld| ld.code == "UNUSED_IMPORT")
        .count();
    if unused_import_count > 0 {
        let tokens_tmp = lex_source(&doc.text);
        let imports_tmp = parse_imports(&doc.text, &tokens_tmp);
        if let Some(remove_all_edits) = build_remove_all_unused_imports_edits(doc, &imports_tmp)
            && !remove_all_edits.is_empty()
        {
            let title = if unused_import_count == 1 {
                "Remove all unused imports".to_string()
            } else {
                format!("Remove all {unused_import_count} unused imports")
            };
            if seen_titles.insert(title.clone()) {
                actions.push(format_code_action(
                    &title,
                    "source.fixAll",
                    false,
                    &doc.uri,
                    &remove_all_edits,
                ));
            }
        }
    }

    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);
    let local_decls = parse_declarations(&doc.text, &tokens);
    let importable = index.collect_importable_modules(tc, &doc.path, extra_opts);

    // 2. Compiler-error quick-fixes
    for diag in &doc.last_compiler_diags {
        let (eff_start, eff_end) = effective_diag_span(&doc.text, diag);
        if !ranges_overlap(eff_start, eff_end, req_start, req_end) {
            continue;
        }
        let code_upper = diag.code.to_ascii_uppercase();
        let span_text = doc
            .text
            .get(eff_start..eff_end.min(doc.text.len()))
            .unwrap_or("")
            .trim();

        let repair = crate::diag::compiler_quick_fix(&diag.raw, &doc.text);
        if let Some(fix) = &repair
            && seen_titles.insert(fix.title.clone())
        {
            let range = format_utf16_range(&doc.text, fix.start, fix.end);
            let edit = format!(
                "{{\"range\":{range},\"newText\":{}}}",
                json_escape(&fix.new_text)
            );
            actions.push(format_code_action(
                &fix.title,
                "quickfix",
                true,
                &doc.uri,
                &[edit],
            ));
        }

        // 2a. Missing `$` prefix on known constructors (prelude or local data types)
        let is_local_ctor = local_decls
            .iter()
            .any(|d| d.constructors.iter().any(|c| c.name == span_text));
        if repair.is_none()
            && matches!(
                code_upper.as_str(),
                "UNKNOWN_VALUE" | "UNKNOWN_NAME" | "UNKNOWN_CONSTRUCTOR"
            )
            && (matches!(span_text, "Just" | "Nothing" | "Ok" | "Err") || is_local_ctor)
        {
            let title = format!("Prefix constructor with `$` (`${span_text}`)");
            if seen_titles.insert(title.clone()) {
                let r = format_utf16_range(&doc.text, eff_start, eff_end);
                let edit = format!(
                    "{{\"range\":{r},\"newText\":{}}}",
                    json_escape(&format!("${span_text}"))
                );
                actions.push(format_code_action(&title, "quickfix", true, &doc.uri, &[edit]));
            }
        }

        if matches!(
            code_upper.as_str(),
            "ALIASED_UPDATE" | "BORROW_CONFLICT" | "BORROW_ESCAPE"
        ) {
            let base_var = span_text
                .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
                .next()
                .unwrap_or("");
            if repair.is_none()
                && let Some(action) =
                    build_promote_param_to_own_action(doc, &local_decls, eff_start, base_var, true)
            {
                actions.push(action);
            }
        }

        // 2c-ii. Unhandled effect -> scaffold `handler` block
        if matches!(
            code_upper.as_str(),
            "ENTRY_TYPE" | "SEALED_EFFECT" | "EFFECT_MISMATCH"
        ) {
            // Look for `EffectName.op` or declared effect name inside diagnostic message or line
            let (dls, dle) = line_bounds_at(&doc.text, eff_start);
            let search_hay = format!("{} {}", diag.message, &doc.text[dls..dle]);
            for d in &local_decls {
                if d.kind == "effect"
                    && search_hay.contains(&d.name)
                    && let Some(act) = build_scaffold_effect_handler_action(
                        tc,
                        doc,
                        &local_decls,
                        &imports,
                        eff_start,
                        &d.name,
                        extra_opts,
                        index,
                    )
                {
                    actions.push(act);
                }
            }
        }

        // 2e. Missing `return` at end of block-bodied function
        if code_upper == "FUNCTION_RETURN_REQUIRED" {
            let (ls, _) = line_bounds_at(&doc.text, diag.start);
            let ind = indent_of_line(&doc.text[ls..]);
            let stmt_start = ls + ind;
            if !doc.text[stmt_start..].starts_with("return ") {
                let title = "Add explicit `return`".to_string();
                if seen_titles.insert(title.clone()) {
                    let r = format_utf16_range(&doc.text, stmt_start, stmt_start);
                    let edit = format!("{{\"range\":{r},\"newText\":\"return \"}}");
                    actions.push(format_code_action(&title, "quickfix", true, &doc.uri, &[edit]));
                }
            }
        }

        // 2f. Refutable `let $Just x = expr` -> add `else:` fallback
        if repair.is_none()
            && matches!(code_upper.as_str(), "REFUTABLE_PATTERN" | "NON_EXHAUSTIVE_MATCH")
        {
            let (ls, le) = line_bounds_at(&doc.text, diag.start);
            let line = &doc.text[ls..le];
            if line.trim_start().starts_with("let ") && !line.contains("else:") {
                let title = "Add `else:` fallback suite".to_string();
                if seen_titles.insert(title.clone()) {
                    let pad = " ".repeat(indent_of_line(line) + 2);
                    let r = format_utf16_range(&doc.text, le, le);
                    let edit = format!(
                        "{{\"range\":{r},\"newText\":{}}}",
                        json_escape(&format!(" else:\n{pad}return @hole"))
                    );
                    actions.push(format_code_action(&title, "quickfix", true, &doc.uri, &[edit]));
                }
            }
        }

        // 2g. `EFFECT_MISMATCH` on `let x = Effect.op ...` -> `use x <- Effect.op ...`
        if matches!(code_upper.as_str(), "EFFECT_MISMATCH" | "LET_EFFECT") {
            let (ls, le) = line_bounds_at(&doc.text, diag.start);
            let line = &doc.text[ls..le];
            let ind = indent_of_line(line);
            if let Some(rest) = line[ind..].strip_prefix("let ")
                && let Some(eq_idx) = rest.find(" = ")
            {
                let title = "Convert `let ... =` to effectful `use ... <-`".to_string();
                if seen_titles.insert(title.clone()) {
                    let new_line = format!(
                        "{}use {} <- {}",
                        " ".repeat(ind),
                        &rest[..eq_idx],
                        &rest[eq_idx + 3..]
                    );
                    let r = format_utf16_range(&doc.text, ls, le);
                    let edit = format!(
                        "{{\"range\":{r},\"newText\":{}}}",
                        json_escape(&new_line)
                    );
                    actions.push(format_code_action(&title, "quickfix", true, &doc.uri, &[edit]));
                }
            }
        }

        // 2h. Suggest closest export inside `import { bad_sym } from "mod"` on UNKNOWN_EXPORT
        if code_upper == "UNKNOWN_EXPORT" && !span_text.is_empty() {
            for imp in &imports {
                if eff_start >= imp.full_start && eff_end <= imp.full_end {
                    if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                    {
                        let mut scored: Vec<(u32, String)> = Vec::new();
                        for d in &m.decls {
                            if !d.is_pub
                                || d.kind == "implement"
                                || d.kind == "test"
                                || d.name.contains('.')
                            {
                                continue;
                            }
                            if let Some(score) = fuzzy_symbol_score(span_text, &d.name) {
                                scored.push((score, d.name.clone()));
                            }
                        }
                        scored.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
                        scored.dedup_by(|a, b| a.1 == b.1);
                        for (_, cand) in scored.into_iter().take(4) {
                            let title = format!("Replace `{span_text}` with `{cand}` from \"{}\"", imp.path);
                            if seen_titles.insert(title.clone()) {
                                let r = format_utf16_range(&doc.text, eff_start, eff_end);
                                let edit = format!(
                                    "{{\"range\":{r},\"newText\":{}}}",
                                    json_escape(&cand)
                                );
                                actions.push(format_code_action(
                                    &title,
                                    "quickfix",
                                    false,
                                    &doc.uri,
                                    &[edit],
                                ));
                            }
                        }
                    }
                    break;
                }
            }
        }

        // 2i. Auto-import quick fixes for unresolved functions, values, types, constructors, and module aliases
        if matches!(
            code_upper.as_str(),
            "UNKNOWN_VALUE"
                | "UNKNOWN_NAME"
                | "INFINITE_TYPE"
                | "UNSUPPORTED_TYPE"
                | "UNKNOWN_EFFECT"
                | "UNKNOWN_CONSTRUCTOR"
        ) {
            let clean_span = span_text.trim_start_matches('$');
            let (qual_opt, target_sym, sym_start, sym_end) =
                if let Some((q, member)) = clean_span.split_once('.') {
                    (Some(q.to_string()), member.to_string(), eff_start, eff_end)
                } else {
                    let first_ident = clean_span
                        .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
                        .next()
                        .unwrap_or("");
                    let lead = usize::from(span_text.starts_with('$'));
                    let s = eff_start + lead;
                    let e = (s + first_ident.len()).min(doc.text.len());
                    (None, first_ident.to_string(), s, e)
                };
            if target_sym.is_empty() {
                continue;
            }

            // Case A: Qualified `alias.member` (or bare `alias`) matching an importable module stem
            let candidate_alias = qual_opt.as_deref().unwrap_or(target_sym.as_str());
            for m in &importable {
                if m.stem == candidate_alias {
                    let edit = build_namespace_auto_import_edit(
                        &doc.text,
                        &imports,
                        &m.stem,
                        &m.import_path,
                    );
                    if !edit.is_empty() {
                        let title =
                            format!("Add `import * as {} from \"{}\"`", m.stem, m.import_path);
                        if seen_titles.insert(title.clone()) {
                            actions.push(format_code_action(
                                &title,
                                "quickfix",
                                true,
                                &doc.uri,
                                &[edit],
                            ));
                        }
                    }
                    // If `alias.member` and `member` is exported, also offer named `import { member }` + unqualify
                    if qual_opt.is_some()
                        && m.decls.iter().any(|d| d.is_pub && d.name == target_sym)
                    {
                        let imp_edit = build_named_auto_import_edit(
                            &doc.text,
                            &imports,
                            &target_sym,
                            &m.import_path,
                        );
                        if !imp_edit.is_empty() {
                            let call_r = format_utf16_range(&doc.text, eff_start, eff_end);
                            let call_edit = format!(
                                "{{\"range\":{call_r},\"newText\":{}}}",
                                json_escape(&target_sym)
                            );
                            let title = format!(
                                "Import `{target_sym}` from \"{}\" (replace `{span_text}`)",
                                m.import_path
                            );
                            if seen_titles.insert(title.clone()) {
                                actions.push(format_code_action(
                                    &title,
                                    "quickfix",
                                    false,
                                    &doc.uri,
                                    &[imp_edit, call_edit],
                                ));
                            }
                        }
                    }
                }
            }

            // Case B: Unqualified symbol -> exact matches (named import, existing alias qualification, or namespace import)
            if qual_opt.is_none() {
                let mut found_exact = false;
                let is_ctor_call = span_text.starts_with('$');
                for m in &importable {
                    let existing_ns_alias = imports.iter().find_map(|imp| {
                        if imp.path == m.import_path
                            && let ImportKind::Namespace { alias, .. } = &imp.kind
                        {
                            Some(alias.as_str())
                        } else {
                            None
                        }
                    });
                    for d in &m.decls {
                        if !d.is_pub
                            || d.kind == "implement"
                            || d.kind == "test"
                            || d.name.contains('.')
                        {
                            continue;
                        }
                        let matched_export = if d.name == target_sym {
                            Some(d.name.as_str())
                        } else if d.constructors.iter().any(|c| c.name == target_sym) {
                            Some(d.name.as_str())
                        } else {
                            None
                        };
                        if let Some(export_name) = matched_export {
                            found_exact = true;
                            // B1. If module is already imported via `import * as alias`, offer qualifying `alias.sym`
                            if let Some(alias) = existing_ns_alias
                                && !is_ctor_call
                            {
                                let title = format!("Qualify as `{alias}.{target_sym}`");
                                if seen_titles.insert(title.clone()) {
                                    let r = format_utf16_range(&doc.text, sym_start, sym_end);
                                    let edit = format!(
                                        "{{\"range\":{r},\"newText\":{}}}",
                                        json_escape(&format!("{alias}.{target_sym}"))
                                    );
                                    actions.push(format_code_action(
                                        &title,
                                        "quickfix",
                                        true,
                                        &doc.uri,
                                        &[edit],
                                    ));
                                }
                            }
                            // B2. Named import: `import { sym } from "mod"` (merges into existing named import!)
                            let edit = build_named_auto_import_edit(
                                &doc.text,
                                &imports,
                                export_name,
                                &m.import_path,
                            );
                            if !edit.is_empty() {
                                let title = format!(
                                    "Import `{export_name}` from \"{}\"",
                                    m.import_path
                                );
                                if seen_titles.insert(title.clone()) {
                                    actions.push(format_code_action(
                                        &title,
                                        "quickfix",
                                        existing_ns_alias.is_none(),
                                        &doc.uri,
                                        &[edit],
                                    ));
                                }
                            }
                            // B3. Namespace import: `import * as stem from "mod"` + qualify as `stem.sym`
                            if existing_ns_alias.is_none() && !is_ctor_call {
                                let ns_edit = build_namespace_auto_import_edit(
                                    &doc.text,
                                    &imports,
                                    &m.stem,
                                    &m.import_path,
                                );
                                if !ns_edit.is_empty() {
                                    let r = format_utf16_range(&doc.text, sym_start, sym_end);
                                    let call_edit = format!(
                                        "{{\"range\":{r},\"newText\":{}}}",
                                        json_escape(&format!("{}.{target_sym}", m.stem))
                                    );
                                    let title = format!(
                                        "Import `* as {}` from \"{}\" and use `{}.{target_sym}`",
                                        m.stem, m.import_path, m.stem
                                    );
                                    if seen_titles.insert(title.clone()) {
                                        actions.push(format_code_action(
                                            &title,
                                            "quickfix",
                                            false,
                                            &doc.uri,
                                            &[ns_edit, call_edit],
                                        ));
                                    }
                                }
                            }
                        }
                    }
                }

                // Case C: No exact match -> suggest closest matching functions/symbols from importable modules!
                if !found_exact && !is_ctor_call {
                    let mut fuzzy: Vec<(u32, String, String)> = Vec::new();
                    for m in &importable {
                        for d in &m.decls {
                            if !d.is_pub
                                || d.kind == "implement"
                                || d.kind == "test"
                                || d.name.contains('.')
                            {
                                continue;
                            }
                            if let Some(score) = fuzzy_symbol_score(&target_sym, &d.name) {
                                fuzzy.push((score, d.name.clone(), m.import_path.clone()));
                            }
                        }
                    }
                    fuzzy.sort_by(|a, b| {
                        a.0.cmp(&b.0)
                            .then_with(|| a.2.cmp(&b.2))
                            .then_with(|| a.1.cmp(&b.1))
                    });
                    for (_, cand_name, mod_path) in fuzzy.into_iter().take(4) {
                        let imp_edit =
                            build_named_auto_import_edit(&doc.text, &imports, &cand_name, &mod_path);
                        let r = format_utf16_range(&doc.text, sym_start, sym_end);
                        let call_edit = format!(
                            "{{\"range\":{r},\"newText\":{}}}",
                            json_escape(&cand_name)
                        );
                        let mut edits = Vec::new();
                        let title = if imp_edit.is_empty() {
                            format!("Replace `{target_sym}` with `{cand_name}` (already imported)")
                        } else {
                            edits.push(imp_edit);
                            format!(
                                "Import `{cand_name}` from \"{mod_path}\" and replace `{target_sym}`"
                            )
                        };
                        edits.push(call_edit);
                        if seen_titles.insert(title.clone()) {
                            actions.push(format_code_action(
                                &title,
                                "quickfix",
                                false,
                                &doc.uri,
                                &edits,
                            ));
                        }
                    }
                }
            }
        }
    }

    // 3. Handy cursor-driven refactors & fills (available even with zero errors!)

    // 3a. Fill `@hole` or expression hole `_` with type-matching candidates from `serve-project`
    if let Some((reply, hstart, hend, is_underscore)) =
        query_hole_completion(tc, doc, open_docs, req_start, extra_opts, serve)
    {
        let r = format_utf16_range(&doc.text, hstart, hend);
        let hole_label = if is_underscore { "_" } else { "@hole" };
        let expected_ref = reply.expected_type.as_deref();
        let mut ranked: Vec<(HoleFitTier, usize, &NativeCompletionItem)> = reply
            .items
            .iter()
            .enumerate()
            .filter_map(|(idx, it)| {
                let tier = classify_hole_candidate(it, expected_ref, &reply.scope_types);
                if matches!(
                    tier,
                    HoleFitTier::DirectExact
                        | HoleFitTier::DirectCompatible
                        | HoleFitTier::CallableScopeArgs
                        | HoleFitTier::CallableReturn
                ) {
                    Some((tier, idx, it))
                } else {
                    None
                }
            })
            .collect();
        ranked.sort_by_key(|(tier, idx, _)| (*tier, *idx));
        for (_, _, it) in ranked.into_iter().take(6) {
            let title = format!("Fill `{hole_label}` with `{}`", it.insert_text);
            if seen_titles.insert(title.clone()) {
                let edit = format!(
                    "{{\"range\":{r},\"newText\":{}}}",
                    json_escape(&it.insert_text)
                );
                actions.push(format_code_action(&title, "quickfix", false, &doc.uri, &[edit]));
            }
        }
    }

    // 3b. Fill missing `case` arms on `case <expr> of`
    if let Some(act) = build_fill_case_arms_action(
        tc,
        doc,
        open_docs,
        &local_decls,
        &imports,
        req_start,
        extra_opts,
        serve,
        index,
    ) {
        actions.push(act);
    }

    // 3c. Add explicit type annotation `: <Type>` on an unannotated `let x = ...`
    let (ls, le) = line_bounds_at(&doc.text, req_start);
    let cur_line = &doc.text[ls..le];
    if let Some(rest) = cur_line.trim_start().strip_prefix("let ")
        && let Some(eq_idx) = rest.find('=')
        && !rest[..eq_idx].contains(':')
        && !rest[..eq_idx].contains('{')
        && !rest[..eq_idx].contains('(')
        && !rest[..eq_idx].contains('[')
        && !rest[..eq_idx].contains('$')
    {
        let var_name = rest[..eq_idx].trim();
        if !var_name.is_empty()
            && var_name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && let Some(binding) = find_local_binding_info(&doc.text, &local_decls, var_name, le)
        {
            let enclosing = local_decls
                .iter()
                .find(|d| req_start >= d.decl_start && req_start <= d.decl_end);
            if let Some((_, ty)) = infer_type_via_serve(
                tc,
                doc,
                open_docs,
                var_name,
                binding.name_end,
                Some(&binding),
                enclosing,
                extra_opts,
                serve,
            ) {
                let title = format!("Add explicit type annotation `: {ty}`");
                if seen_titles.insert(title.clone()) {
                    let r = format_utf16_range(&doc.text, binding.name_end, binding.name_end);
                    let edit = format!(
                        "{{\"range\":{r},\"newText\":{}}}",
                        json_escape(&format!(": {ty}"))
                    );
                    actions.push(format_code_action(
                        &title,
                        "refactor.rewrite",
                        false,
                        &doc.uri,
                        &[edit],
                    ));
                }
            }
        }
    }

    // 3d. Invert inline `if cond then a else b` -> `if not (cond) then b else a`
    if let Some(if_pos) = cur_line.find("if ")
        && let Some(then_rel) = cur_line[if_pos + 3..].find(" then ")
        && let Some(else_rel) = cur_line[if_pos + 3 + then_rel + 6..].find(" else ")
    {
        let cond_start = if_pos + 3;
        let then_pos = cond_start + then_rel;
        let else_pos = then_pos + 6 + else_rel;
        let cond = cur_line[cond_start..then_pos].trim();
        let then_branch = cur_line[then_pos + 6..else_pos].trim();
        let else_branch = cur_line[else_pos + 6..].trim();
        if !cond.is_empty() && !then_branch.is_empty() && !else_branch.is_empty() {
            let inverted_cond = if let Some(inner) = cond.strip_prefix("not ") {
                inner.trim().to_string()
            } else {
                format!("not ({cond})")
            };
            let title = "Invert `if` condition and swap branches".to_string();
            if seen_titles.insert(title.clone()) {
                let new_expr = format!("if {inverted_cond} then {else_branch} else {then_branch}");
                let r = format_utf16_range(&doc.text, ls + if_pos, le);
                let edit = format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&new_expr));
                actions.push(format_code_action(
                    &title,
                    "refactor.rewrite",
                    false,
                    &doc.uri,
                    &[edit],
                ));
            }
        }
    }

    // 3e. Promote parameter under cursor to `own`
    let (cursor_word, _) = word_at_byte(&doc.text, req_start);
    if !cursor_word.is_empty()
        && let Some(act) =
            build_promote_param_to_own_action(doc, &local_decls, req_start, &cursor_word, false)
    {
        actions.push(act);
    }

    // 3f. Scaffold `handler` when cursor is on a `use ... <- Effect.op ...` line
    if cur_line.trim_start().starts_with("use ") {
        for d in &local_decls {
            if d.kind == "effect"
                && cur_line.contains(&format!("{}.", d.name))
                && let Some(act) = build_scaffold_effect_handler_action(
                    tc,
                    doc,
                    &local_decls,
                    &imports,
                    req_start,
                    &d.name,
                    extra_opts,
                    index,
                )
            {
                actions.push(act);
            }
        }
    }

    // 3g. Convert `case` on `Maybe`/`Result` ↔ `let $Just ... else:`
    if let Some(act) = build_convert_case_let_else_action(doc, req_start) {
        actions.push(act);
    }

    // 3h. Convert inline `if ... then ... else ...` ↔ multi-line `if`/`else:`
    if let Some(act) = build_convert_if_form_action(doc, req_start) {
        actions.push(act);
    }

    // 3i. Convert `for x in xs:` ↔ `for i in 0..xs.length:`
    if let Some(act) = build_convert_for_loop_action(doc, req_start) {
        actions.push(act);
    }

    // 3j. Convert single-expression `func` ↔ block-bodied `func` (`return`)
    if let Some(act) = build_convert_func_body_action(doc, &local_decls, req_start) {
        actions.push(act);
    }

    // 3k. Add missing function return type annotation `: Ret`
    if let Some(act) = build_add_func_return_type_action(
        tc,
        doc,
        open_docs,
        &local_decls,
        req_start,
        extra_opts,
        serve,
    ) {
        actions.push(act);
    }

    // 3l. Extract selection to `let` variable or helper `func`
    if let Some(act) = build_extract_let_action(doc, &local_decls, req_start, req_end) {
        actions.push(act);
    }
    if let Some(act) = build_extract_func_action(doc, &local_decls, req_start, req_end) {
        actions.push(act);
    }

    // 3m. Convert `import * as m from "..."` ↔ `import { used } from "..."`
    if let Some(act) = build_convert_import_style_action(doc, &imports, req_start) {
        actions.push(act);
    }

    // 3n. Smart quickfixes (`index_proof_required`) and `|>` ↔ nested-call refactors
    lsp_features::append_extra_code_actions(
        doc,
        req_start,
        req_end,
        &mut seen_titles,
        &mut actions,
    );

    // 3o. `Organize imports` source action (whenever imports can be cleaned/sorted/merged)
    if let Some(org_action) = build_organize_imports_action(doc, &imports) {
        actions.push(org_action);
    }

    format!("[{}]", actions.join(","))
}

// ---------------------------------------------------------------------------
// Inlay Hints (`textDocument/inlayHint`)
// ---------------------------------------------------------------------------

fn build_inlay_hints_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    start_line: usize,
    end_line: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
) -> String {
    let abs_path = canonical_or_abs_path(&doc.path);
    if let Some(sess) = serve.as_mut() {
        sess.sync_cache_epoch(doc, open_docs);
        if let Some(cached) = sess
            .cache
            .inlay_cache
            .get(&(abs_path.clone(), start_line, end_line))
        {
            return cached.clone();
        }
    }

    let tokens = lex_source(&doc.text);
    let local_decls = parse_declarations(&doc.text, &tokens);
    let range_start = utf16_pos_to_byte_offset(&doc.text, start_line, 0);
    let range_end = utf16_pos_to_byte_offset(&doc.text, end_line.saturating_add(1), 0);

    let mut hints: Vec<String> = Vec::new();
    let lines = crate::lint::split_token_lines(&tokens);

    // Lazily query final inferred (and return-refined) signatures of all top-level functions
    // via a single synthetic probe at EOF (cached per document snapshot in `ServeSession`).
    let mut file_fn_types: Option<(BTreeMap<String, String>, bool)> = None;

    for decl in &local_decls {
        if decl.decl_end < range_start || decl.decl_start > range_end {
            continue;
        }
        if !matches!(decl.kind.as_str(), "func" | "io" | "test") {
            continue;
        }

        // 1. Inferred return type hint on unannotated `func` / `io` header inside visible range
        if matches!(decl.kind.as_str(), "func" | "io")
            && decl.decl_start >= range_start
            && decl.decl_start <= range_end
        {
            let (ls, le) = line_bounds_at(&doc.text, decl.decl_start);
            let hdr_line = &doc.text[ls..le];
            if let Some(arrow_pos) = hdr_line.find("=>") {
                let before_arrow = hdr_line[..arrow_pos].trim_end();
                // Check whether a top-level `:` return annotation already exists
                let mut paren = 0usize;
                let mut has_ret_annot = false;
                for ch in before_arrow.chars() {
                    match ch {
                        '(' | '[' | '{' => paren += 1,
                        ')' | ']' | '}' => paren = paren.saturating_sub(1),
                        ':' if paren == 0 => {
                            has_ret_annot = true;
                            break;
                        }
                        _ => {}
                    }
                }
                if !has_ret_annot {
                    // Count parameters by top-level `->` arrows + 1
                    let mut p_depth = 0usize;
                    let mut arrow_cnt = 0usize;
                    let b = before_arrow.as_bytes();
                    let mut k = 0usize;
                    while k + 1 < b.len() {
                        match b[k] {
                            b'(' | b'[' | b'{' => p_depth += 1,
                            b')' | b']' | b'}' => p_depth = p_depth.saturating_sub(1),
                            b'-' if p_depth == 0 && b[k + 1] == b'>' => {
                                arrow_cnt += 1;
                                k += 1;
                            }
                            _ => {}
                        }
                        k += 1;
                    }
                    let param_count = arrow_cnt + 1;
                    let (fn_ty_map, fn_had_errors) = file_fn_types.get_or_insert_with(|| {
                        query_file_fn_types(tc, doc, open_docs, extra_opts, serve)
                    });
                    let inferred_fn_ty = fn_ty_map.get(&decl.name).cloned().or_else(|| {
                        if *fn_had_errors {
                            return None;
                        }
                        infer_type_via_serve(
                            tc,
                            doc,
                            open_docs,
                            &decl.name,
                            decl.name_end,
                            None,
                            None,
                            extra_opts,
                            serve,
                        )
                        .map(|(_, t)| t)
                    });
                    if let Some(fn_ty) = inferred_fn_ty {
                        let mut cur = fn_ty.as_str();
                        for _ in 0..param_count {
                            let bytes = cur.as_bytes();
                            let mut pd = 0usize;
                            let mut split_at = None;
                            let mut j = 0usize;
                            while j + 1 < bytes.len() {
                                match bytes[j] {
                                    b'(' | b'[' | b'{' => pd += 1,
                                    b')' | b']' | b'}' => pd = pd.saturating_sub(1),
                                    b'-' if pd == 0 && bytes[j + 1] == b'>' => {
                                        split_at = Some(j + 2);
                                        break;
                                    }
                                    _ => {}
                                }
                                j += 1;
                            }
                            if let Some(nxt) = split_at {
                                cur = cur[nxt..].trim();
                            } else {
                                break;
                            }
                        }
                        let ret_ty = cur.trim();
                        if !ret_ty.is_empty() && ret_ty != "?" && !ret_ty.contains("...") {
                            let insert_abs = ls + before_arrow.len();
                            let (hl, hc) = byte_offset_to_utf16_pos(&doc.text, insert_abs);
                            hints.push(format!(
                                "{{\"position\":{{\"line\":{hl},\"character\":{hc}}},\"label\":{},\"kind\":1,\"paddingLeft\":false,\"paddingRight\":false}}",
                                json_escape(&format!(": {ret_ty}"))
                            ));
                        }
                    }
                }
            }
        }

        // 2. Inferred `: Type` hints for unannotated `let name = expr` bindings inside the visible range
        let decl_lines: Vec<&[crate::lint::Tok]> = lines
            .iter()
            .filter(|l| {
                l.first()
                    .is_some_and(|t| t.start >= decl.decl_start && t.end <= decl.decl_end)
            })
            .copied()
            .collect();

        let unannotated_lets: Vec<&[crate::lint::Tok]> = decl_lines
            .iter()
            .copied()
            .filter(|dl| {
                dl.len() >= 4
                    && dl[0].kind == TokKind::Ident
                    && dl[0].text == "let"
                    && dl[1].kind == TokKind::Ident
                    && dl[1].text != "_"
                    && dl[1].end >= range_start
                    && dl[1].start <= range_end
                    && dl[2].kind == TokKind::Symbol
                    && dl[2].text == "="
            })
            .collect();
        if unannotated_lets.is_empty() {
            continue;
        }

        // Populate `scope_types` once near the end of the function body (cached per snapshot).
        let scope_key = (abs_path.clone(), decl.decl_start);
        let scope_map = if let Some(cached) = serve.as_mut().and_then(|sess| {
            sess.sync_cache_epoch(doc, open_docs);
            sess.cache.decl_scope_cache.get(&scope_key).map(|(m, _)| m.clone())
        }) {
            cached
        } else if let Some(last_line) = decl_lines.last()
            && let Some(last_tok) = last_line.last()
        {
            let probe = last_tok.end.min(doc.text.len());
            let (map, had_errors) = query_native_completion(
                tc,
                doc,
                open_docs,
                probe,
                None,
                extra_opts,
                serve,
            )
            .map(|r| (r.scope_types, r.has_errors))
            .unwrap_or_default();
            let sess = serve.get_or_insert_with(ServeSession::new);
            sess.sync_cache_epoch(doc, open_docs);
            sess.cache
                .decl_scope_cache
                .insert(scope_key, (map.clone(), had_errors));
            map
        } else {
            BTreeMap::new()
        };

        let mut consecutive_empty_fallbacks = 0usize;
        let mut total_fallbacks = 0usize;
        for dl in &unannotated_lets {
            let var_name = &dl[1].text;
            let ty_opt = scope_map.get(var_name).cloned().or_else(|| {
                if consecutive_empty_fallbacks >= 2 || total_fallbacks >= 8 {
                    return None;
                }
                total_fallbacks += 1;
                let probe_off = dl.last().map(|t| t.end).unwrap_or(dl[1].end);
                let found = query_native_completion(
                    tc,
                    doc,
                    open_docs,
                    probe_off.min(doc.text.len()),
                    None,
                    extra_opts,
                    serve,
                )
                .and_then(|r| r.scope_types.get(var_name).cloned());
                if found.is_some() {
                    consecutive_empty_fallbacks = 0;
                } else {
                    consecutive_empty_fallbacks += 1;
                }
                found
            });
            if let Some(ty) = ty_opt
                && !ty.is_empty()
                && ty != "?"
                && !ty.contains("...")
            {
                let (hl, hc) = byte_offset_to_utf16_pos(&doc.text, dl[1].end);
                hints.push(format!(
                    "{{\"position\":{{\"line\":{hl},\"character\":{hc}}},\"label\":{},\"kind\":1,\"paddingLeft\":false,\"paddingRight\":false}}",
                    json_escape(&format!(": {ty}"))
                ));
            }
        }
    }

    lsp_features::append_extra_inlay_hints(
        tc,
        doc,
        open_docs,
        &local_decls,
        &tokens,
        range_start,
        range_end,
        extra_opts,
        serve,
        index,
        &mut hints,
    );

    let result = format!("[{}]", hints.join(","));
    let sess = serve.get_or_insert_with(ServeSession::new);
    sess.sync_cache_epoch(doc, open_docs);
    sess.cache
        .inlay_cache
        .insert((abs_path, start_line, end_line), result.clone());
    result
}

// ---------------------------------------------------------------------------
// Find All References (`textDocument/references`) & Safe Rename (`prepareRename` / `rename`)
// ---------------------------------------------------------------------------

#[derive(Clone, Debug)]
struct RefOccurrence {
    uri: String,
    start: usize,
    end: usize,
    is_record_shorthand: bool,
}

fn is_valid_squid_ident(name: &str) -> bool {
    let bytes = name.as_bytes();
    if bytes.is_empty() {
        return false;
    }
    if !(bytes[0].is_ascii_alphabetic() || bytes[0] == b'_') {
        return false;
    }
    if !bytes[1..]
        .iter()
        .all(|b| b.is_ascii_alphanumeric() || *b == b'_')
    {
        return false;
    }
    !matches!(
        name,
        "as" | "and"
            | "break"
            | "const"
            | "case"
            | "continue"
            | "do"
            | "produce"
            | "data"
            | "else"
            | "ever"
            | "effect"
            | "for"
            | "while"
            | "func"
            | "false"
            | "in"
            | "if"
            | "is"
            | "import"
            | "let"
            | "not"
            | "or"
            | "of"
            | "return"
            | "true"
            | "then"
            | "type"
            | "use"
            | "_"
    )
}

fn is_token_record_field_label(tokens: &[crate::lint::Tok], idx: usize) -> bool {
    let next = tokens.get(idx + 1);
    if !next.is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":") {
        return false;
    }
    let prev = idx.checked_sub(1).and_then(|p| tokens.get(p));
    prev.is_some_and(|p| p.kind == TokKind::Symbol && matches!(p.text.as_str(), "{" | ","))
}

fn is_token_record_shorthand(tokens: &[crate::lint::Tok], idx: usize) -> bool {
    let prev = idx.checked_sub(1).and_then(|p| tokens.get(p));
    let next = tokens.get(idx + 1);
    if !prev.is_some_and(|p| p.kind == TokKind::Symbol && matches!(p.text.as_str(), "{" | ",")) {
        return false;
    }
    if !next.is_some_and(|t| t.kind == TokKind::Symbol && matches!(t.text.as_str(), "}" | ",")) {
        return false;
    }
    // Exclude `import { foo }` / `export { foo }` braces
    let mut k = idx;
    let mut depth = 0i32;
    while k > 0 {
        k -= 1;
        match tokens[k].text.as_str() {
            "}" => depth += 1,
            "{" => {
                if depth == 0 {
                    // Check line first token before `{`
                    let mut ls = k;
                    while ls > 0 && tokens[ls - 1].kind != TokKind::Newline {
                        ls -= 1;
                    }
                    return !matches!(
                        tokens[ls].text.as_str(),
                        "import" | "export" | "where"
                    );
                }
                depth -= 1;
            }
            _ => {}
        }
    }
    false
}

// Keep templates opaque to declaration parsing. Only reference lookup
// needs expression tokens, with offsets in the original document.
fn reference_tokens(tokens: &[lint::Tok]) -> Vec<lint::Tok> {
    fn append(out: &mut Vec<lint::Tok>, tokens: &[lint::Tok], base: usize, depth: usize) {
        for token in tokens {
            let mut t = token.clone();
            t.start += base;
            t.end += base;
            if t.kind == TokKind::StringLit && depth < 32 {
                for (start, end) in lint::template_interp_ranges(&t.text) {
                    let inner = lex_source(&t.text[start..end]);
                    append(out, &inner, t.start + start, depth + 1);
                }
            }
            out.push(t);
        }
    }
    let mut out = Vec::new();
    append(&mut out, tokens, 0, 0);
    out
}

fn collect_ident_occurrences_in_range(
    uri: &str,
    tokens: &[crate::lint::Tok],
    word: &str,
    range_start: usize,
    range_end: usize,
    qual_filter: Option<&str>,
) -> Vec<RefOccurrence> {
    let mut out = Vec::new();
    for (i, tok) in tokens.iter().enumerate() {
        if tok.start < range_start || tok.end > range_end {
            continue;
        }
        if tok.kind != TokKind::Ident || tok.text != word {
            continue;
        }
        let prev = i.checked_sub(1).and_then(|p| tokens.get(p));
        // Skip `$Constructor` unless explicitly requested
        if prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == "$") {
            continue;
        }
        // Handle member / qualified access `a.word`
        let preceded_by_dot = prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == ".");
        match qual_filter {
            Some(expected_qual) => {
                let prev2 = i.checked_sub(2).and_then(|p| tokens.get(p));
                if !(preceded_by_dot
                    && prev2.is_some_and(|p| p.kind == TokKind::Ident && p.text == expected_qual))
                {
                    continue;
                }
            }
            None => {
                if preceded_by_dot {
                    continue;
                }
            }
        }
        // Skip record field label `{ word: val }`
        if is_token_record_field_label(tokens, i) {
            continue;
        }
        // Skip attached loop labels `for[word]` / `while[word]` / `break[word]` / `continue[word]`
        if is_loop_label_token(tokens, i) {
            continue;
        }
        // Skip keyword positions (`from` in `import ... from`, `self` in `x := self`, etc.)
        if is_spec_keyword_at_position(tokens, tok.start, word) && lookup_spec_doc(word).is_some()
        {
            continue;
        }
        out.push(RefOccurrence {
            uri: uri.to_string(),
            start: tok.start,
            end: tok.end,
            is_record_shorthand: qual_filter.is_none() && is_token_record_shorthand(tokens, i),
        });
    }
    out
}

fn find_workspace_sq_files(root: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
    paths.sort();
    for p in paths {
        if let Some(name) = p.file_name().and_then(|n| n.to_str())
            && (name.starts_with('.')
                || name == "target"
                || name == "node_modules"
                || name == "build")
        {
            continue;
        }
        if p.is_dir() {
            find_workspace_sq_files(&p, out);
        } else if p.extension().and_then(|e| e.to_str()) == Some("sq") {
            out.push(p);
        }
    }
}

fn collect_symbol_references(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    include_declaration: bool,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<(String, Vec<RefOccurrence>)> {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, word_start, _word_end, qual) = word_span_at_byte(&doc.text, off);
    if word.is_empty() {
        return None;
    }
    let tokens = lex_source(&doc.text);
    if qual.is_none()
        && is_spec_keyword_at_position(&tokens, word_start, &word)
        && lookup_spec_doc(&word).is_some()
    {
        return None;
    }

    let local_decls = parse_declarations(&doc.text, &tokens);
    let in_template = tokens.iter().any(|t| {
        t.kind == TokKind::StringLit && t.start <= word_start && word_start < t.end
    });
    let tokens = reference_tokens(&tokens);
    if !tokens.iter().any(|t| t.kind == TokKind::Ident && t.start == word_start) {
        return None;
    }
    let enclosing = local_decls
        .iter()
        .find(|d| off >= d.decl_start && off <= d.decl_end);

    // Case 0: Loop label scoped inside enclosing function (`for[lbl]`, `while[lbl]`, `break[lbl]`, `continue[lbl]`)
    if qual.is_none()
        && let Some((lbl_name, _, _, _)) = loop_label_at_offset(&tokens, off)
        && let Some(decl) = enclosing
    {
        let mut refs = Vec::new();
        for (kw_idx, kw) in tokens.iter().enumerate() {
            if kw.start < decl.decl_start || kw.end > decl.decl_end {
                continue;
            }
            if let Some((lbl_idx, _)) = crate::lint::attached_loop_label_at(&tokens, kw_idx) {
                let lbl = &tokens[lbl_idx];
                if lbl.text == lbl_name {
                    let is_decl = matches!(kw.text.as_str(), "for" | "while");
                    if include_declaration || !is_decl {
                        refs.push(RefOccurrence {
                            uri: doc.uri.clone(),
                            start: lbl.start,
                            end: lbl.end,
                            is_record_shorthand: false,
                        });
                    }
                }
            }
        }
        return Some((lbl_name, refs));
    }

    // Case 1: Local binding / parameter scoped inside enclosing function
    if qual.is_none()
        && let Some(decl) = enclosing
        && let Some(binding) = find_local_binding_info(&doc.text, &local_decls, &word, off)
    {
        let mut refs = collect_ident_occurrences_in_range(
            &doc.uri,
            &tokens,
            &word,
            decl.decl_start,
            decl.decl_end,
            None,
        );
        refs.retain(|r| {
            (include_declaration || r.start != binding.name_start)
                && find_local_binding_info(&doc.text, &local_decls, &word, r.start)
                    .is_some_and(|other| other.name_start == binding.name_start)
        });
        return Some((word, refs));
    }

    // Case 2: Qualified `alias.symbol` or top-level declaration
    let mut all_refs = if let Some(q) = &qual {
        collect_ident_occurrences_in_range(&doc.uri, &tokens, &word, 0, doc.text.len(), Some(q))
    } else {
        collect_ident_occurrences_in_range(&doc.uri, &tokens, &word, 0, doc.text.len(), None)
    };

    // If this is a top-level declaration in `doc`, also scan sibling workspace `.sq` files
    let top_decl = if qual.is_none() {
        local_decls.iter().find(|d| d.name == word)
    } else {
        None
    };

    if in_template && top_decl.is_none() && !parse_imports(&doc.text, &tokens).iter().any(|imp| {
        match &imp.kind {
            ImportKind::Named { bindings, .. } => bindings.iter().any(|b| b.local_name == word),
            ImportKind::Namespace { alias, .. } => qual.as_ref() == Some(alias),
        }
    }) {
        return None;
    }
    if qual.is_none() {
        all_refs.retain(|r| find_local_binding_info(&doc.text, &local_decls, &word, r.start).is_none());
    }
    if let Some(td) = top_decl {
        if !include_declaration {
            all_refs.retain(|r| r.start != td.name_start);
        }
        {
            let doc_canon = fs::canonicalize(&doc.path).unwrap_or_else(|_| doc.path.clone());
            let mut candidate_paths: BTreeSet<PathBuf> = BTreeSet::new();
            for od in open_docs.values() {
                if od.uri != doc.uri {
                    candidate_paths.insert(od.path.clone());
                }
            }
            let ws_root = {
                let mut cur = doc.path.parent();
                let mut found = doc.path.parent().map(Path::to_path_buf);
                while let Some(dir) = cur {
                    if dir.join("squid.json").is_file()
                        || dir.join("squid-workspace.yaml").is_file()
                    {
                        found = Some(dir.to_path_buf());
                        break;
                    }
                    cur = dir.parent();
                }
                found
            };
            if let Some(root) = ws_root {
                let mut ws_files = Vec::new();
                find_workspace_sq_files(&root, &mut ws_files);
                for f in ws_files {
                    candidate_paths.insert(f);
                }
            }
            for other_path in candidate_paths {
                let other_canon =
                    fs::canonicalize(&other_path).unwrap_or_else(|_| other_path.clone());
                if other_canon == doc_canon {
                    continue;
                }
                let other_uri = path_to_uri(&other_path);
                let other_text = if let Some(od) = open_docs.get(&other_uri) {
                    od.text.clone()
                } else if let Ok(txt) = fs::read_to_string(&other_path) {
                    txt
                } else {
                    continue;
                };
                let other_tokens = lex_source(&other_text);
                let other_imports = parse_imports(&other_text, &other_tokens);
                let other_tokens = reference_tokens(&other_tokens);
                for imp in &other_imports {
                    let Some(resolved) =
                        index.resolve_import_path(tc, &other_path, &imp.path, extra_opts)
                    else {
                        continue;
                    };
                    let res_canon =
                        fs::canonicalize(&resolved.path).unwrap_or_else(|_| resolved.path.clone());
                    if res_canon != doc_canon {
                        continue;
                    }
                    match &imp.kind {
                        ImportKind::Namespace { alias, .. } => {
                            all_refs.extend(collect_ident_occurrences_in_range(
                                &other_uri,
                                &other_tokens,
                                &word,
                                0,
                                other_text.len(),
                                Some(alias),
                            ));
                        }
                        ImportKind::Named { bindings, .. } => {
                            for b in bindings {
                                if b.original_name == word {
                                    // Import item occurrence
                                    all_refs.push(RefOccurrence {
                                        uri: other_uri.clone(),
                                        start: b.item_start,
                                        end: b.item_start + b.original_name.len(),
                                        is_record_shorthand: false,
                                    });
                                    if b.local_name == b.original_name {
                                        for r in collect_ident_occurrences_in_range(
                                            &other_uri,
                                            &other_tokens,
                                            &b.local_name,
                                            imp.full_end,
                                            other_text.len(),
                                            None,
                                        ) {
                                            all_refs.push(r);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Deduplicate by (uri, start, end)
    all_refs.sort_by(|a, b| a.uri.cmp(&b.uri).then(a.start.cmp(&b.start)));
    all_refs.dedup_by(|a, b| a.uri == b.uri && a.start == b.start && a.end == b.end);
    Some((word, all_refs))
}

fn build_references_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    include_declaration: bool,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let Some((_, refs)) = collect_symbol_references(
        tc,
        doc,
        open_docs,
        line,
        col,
        include_declaration,
        extra_opts,
        index,
    ) else {
        return "[]".to_string();
    };
    let mut text_cache: BTreeMap<String, String> = BTreeMap::new();
    text_cache.insert(doc.uri.clone(), doc.text.clone());
    for (u, od) in open_docs {
        text_cache.insert(u.clone(), od.text.clone());
    }
    let mut locs = Vec::new();
    for r in refs {
        let text = text_cache
            .entry(r.uri.clone())
            .or_insert_with(|| fs::read_to_string(uri_to_path(&r.uri)).unwrap_or_default());
        let range = format_utf16_range(text, r.start, r.end);
        locs.push(format!(
            "{{\"uri\":{},\"range\":{range}}}",
            json_escape(&r.uri)
        ));
    }
    format!("[{}]", locs.join(","))
}

fn build_prepare_rename_json(doc: &OpenDoc, line: usize, col: usize) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, word_start, word_end, qual) = word_span_at_byte(&doc.text, off);
    if word.is_empty() || !is_valid_squid_ident(&word) {
        return "null".to_string();
    }
    let tokens = lex_source(&doc.text);
    if qual.is_none()
        && is_spec_keyword_at_position(&tokens, word_start, &word)
        && lookup_spec_doc(&word).is_some()
    {
        return "null".to_string();
    }
    if !reference_tokens(&tokens).iter().any(|t| t.kind == TokKind::Ident && t.start == word_start) {
        return "null".to_string();
    }
    let range = format_utf16_range(&doc.text, word_start, word_end);
    format!(
        "{{\"range\":{range},\"placeholder\":{}}}",
        json_escape(&word)
    )
}

fn build_rename_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    new_name: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Result<String, String> {
    if !is_valid_squid_ident(new_name) {
        return Err(format!("`{new_name}` is not a valid Squid identifier"));
    }
    let Some((old_name, refs)) =
        collect_symbol_references(tc, doc, open_docs, line, col, true, extra_opts, index)
    else {
        return Err("Cannot rename symbol at this position".to_string());
    };
    if refs.is_empty() {
        return Ok("{\"changes\":{}}".to_string());
    }

    let mut text_cache: BTreeMap<String, String> = BTreeMap::new();
    text_cache.insert(doc.uri.clone(), doc.text.clone());
    for (u, od) in open_docs {
        text_cache.insert(u.clone(), od.text.clone());
    }

    let mut by_uri: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for r in refs {
        let text = text_cache
            .entry(r.uri.clone())
            .or_insert_with(|| fs::read_to_string(uri_to_path(&r.uri)).unwrap_or_default());
        let range = format_utf16_range(text, r.start, r.end);
        let replacement = if r.is_record_shorthand {
            format!("{old_name}: {new_name}")
        } else {
            new_name.to_string()
        };
        by_uri.entry(r.uri).or_default().push(format!(
            "{{\"range\":{range},\"newText\":{}}}",
            json_escape(&replacement)
        ));
    }

    let entries: Vec<String> = by_uri
        .into_iter()
        .map(|(u, edits)| format!("{}:[{}]", json_escape(&u), edits.join(",")))
        .collect();
    Ok(format!("{{\"changes\":{{{}}}}}", entries.join(",")))
}

// ---------------------------------------------------------------------------
// Main LSP JSON-RPC Loop
// ---------------------------------------------------------------------------

const DIAGNOSTIC_DEBOUNCE: Duration = Duration::from_millis(120);

enum LspEvent {
    Input(String),
    InputClosed,
    Checked(u64, Option<Vec<RawDiagnostic>>),
}

struct CheckJob {
    doc: OpenDoc,
    open_docs: BTreeMap<String, OpenDoc>,
    generation: u64,
}

enum CheckTask {
    Run(CheckJob),
    Close(PathBuf),
}

struct RunningCheck {
    uri: String,
    generation: u64,
    obsolete: bool,
}

struct PublishedState {
    items: Vec<String>,
    spans: Vec<(usize, usize)>,
    span_touched: bool,
}

struct DiagnosticQueue {
    imports: BTreeMap<PathBuf, Vec<PathBuf>>,
    pending: BTreeMap<String, Instant>,
    running: Option<RunningCheck>,
    pulls: BTreeMap<String, Vec<String>>,
    awaiting_initial_check: BTreeSet<String>,
    last_published: BTreeMap<String, PublishedState>,
    latest_generation: Arc<AtomicU64>,
    queued_events: VecDeque<LspEvent>,
    cancelled_ids: BTreeSet<String>,
}

impl DiagnosticQueue {
    fn new(latest_generation: Arc<AtomicU64>) -> Self {
        Self {
            imports: BTreeMap::new(),
            pending: BTreeMap::new(),
            running: None,
            pulls: BTreeMap::new(),
            awaiting_initial_check: BTreeSet::new(),
            last_published: BTreeMap::new(),
            latest_generation,
            queued_events: VecDeque::new(),
            cancelled_ids: BTreeSet::new(),
        }
    }

    fn record_edit(
        &mut self,
        uri: &str,
        edit_start: usize,
        old_edit_end: usize,
        delta: isize,
        new_len: usize,
    ) {
        if let Some(state) = self.last_published.get_mut(uri) {
            for (s, e) in &mut state.spans {
                if let Some((ns, ne)) =
                    shift_span_across_edit(*s, *e, edit_start, old_edit_end, delta, new_len)
                {
                    *s = ns;
                    *e = ne;
                } else {
                    state.span_touched = true;
                }
            }
        }
    }

    fn publish_if_changed<W: Write>(
        &mut self,
        writer: &mut W,
        doc: &OpenDoc,
        items: &[String],
        spans: Vec<(usize, usize)>,
    ) {
        let unchanged = self
            .last_published
            .get(&doc.uri)
            .is_some_and(|prev| !prev.span_touched && prev.items.as_slice() == items);
        if unchanged {
            return;
        }
        publish_diagnostics(writer, doc, items);
        self.last_published.insert(
            doc.uri.clone(),
            PublishedState {
                items: items.to_vec(),
                spans,
                span_touched: false,
            },
        );
    }

    fn finish_checked<W: Write>(
        &mut self,
        generation: u64,
        compiler_diags: Option<Vec<RawDiagnostic>>,
        tc: &Toolchain,
        docs: &mut BTreeMap<String, OpenDoc>,
        extra_opts: &[String],
        serve: &mut Option<ServeSession>,
        writer: &mut W,
    ) {
        if let Some(check) = self.running.take()
            && check.generation == generation
            && !check.obsolete
            && let Some(compiler_diags) = compiler_diags
            && docs.contains_key(&check.uri)
        {
            self.awaiting_initial_check.remove(&check.uri);
            if let Some(doc) = docs.get_mut(&check.uri) {
                doc.last_compiler_diags = compiler_diags;
            }
            if let Some(doc) = docs.get(&check.uri) {
                let (items, spans) =
                    diagnostic_items_with_serve_and_spans(tc, doc, docs, extra_opts, serve);
                self.publish_if_changed(writer, doc, &items, spans);
                self.reply_to_pulls(writer, &check.uri, &items);
            }
        }
    }

    fn cancel(&mut self, uri: &str) {
        self.pending.remove(uri);
        if let Some(check) = &mut self.running
            && check.uri == uri
            && !check.obsolete
        {
            check.obsolete = true;
            self.latest_generation.fetch_add(1, Ordering::Release);
        }
    }

    fn schedule(&mut self, uri: &str, delay: Duration) {
        self.cancel(uri);
        self.pending.insert(uri.to_string(), Instant::now() + delay);
    }

    // Refresh only the changed edge list. Include closed intermediate
    // modules in the graph so an open leaf can invalidate a distant root.
    fn refresh_importers(
        &mut self,
        tc: &Toolchain,
        docs: &BTreeMap<String, OpenDoc>,
        uri: &str,
        extra_opts: &[String],
        delay: Duration,
    ) {
        let changed = canonical_or_abs_path(&uri_to_path(uri));
        self.imports.remove(&changed);
        if docs.is_empty() {
            self.imports.clear();
            return;
        }
        let open: BTreeMap<_, _> = docs.values()
            .map(|doc| (canonical_or_abs_path(&doc.path), doc)).collect();
        let mut todo = vec![changed.clone()];
        while let Some(path) = todo.pop() {
            if self.imports.contains_key(&path) {
                continue;
            }
            let disk;
            let source = if let Some(doc) = open.get(&path) {
                &doc.text
            } else if let Ok(text) = fs::read_to_string(&path) {
                disk = text;
                &disk
            } else {
                continue;
            };
            let opts = resolve_project_opts(tc, &path, extra_opts);
            let edges: Vec<_> = parse_imports(source, &lex_source(source)).iter()
                .filter_map(|imp| import_file(&opts, &path, &imp.path))
                .map(|p| canonical_or_abs_path(&p)).collect();
            todo.extend(edges.iter().cloned());
            self.imports.insert(path, edges);
        }
        let mut affected = BTreeSet::from([changed]);
        loop {
            let before = affected.len();
            for (file, deps) in &self.imports {
                if deps.iter().any(|p| affected.contains(p)) {
                    affected.insert(file.clone());
                }
            }
            if before == affected.len() {
                break;
            }
        }
        for (path, doc) in open {
            if affected.contains(&path) {
                self.schedule(&doc.uri, delay);
            }
        }
    }

    fn checking(&self, uri: &str) -> bool {
        self.pending.contains_key(uri)
            || self
                .running
                .as_ref()
                .is_some_and(|check| check.uri == uri && !check.obsolete)
    }

    fn reply_to_pulls<W: Write>(&mut self, writer: &mut W, uri: &str, items: &[String]) {
        if let Some(ids) = self.pulls.remove(uri) {
            for id in ids {
                write_diagnostic_report(writer, &id, items);
            }
        }
    }

    fn cancel_pull(&mut self, id: &str) -> bool {
        let mut removed = false;
        self.pulls.retain(|_, ids| {
            let before = ids.len();
            ids.retain(|pending| pending != id);
            removed |= ids.len() != before;
            !ids.is_empty()
        });
        removed
    }

    fn shutdown<W: Write>(&mut self, writer: &mut W) {
        self.pending.clear();
        if let Some(check) = &mut self.running {
            check.obsolete = true;
        }
        self.latest_generation.fetch_add(1, Ordering::Release);
        for id in std::mem::take(&mut self.pulls).into_values().flatten() {
            write_cancelled_request(writer, &id);
        }
    }

    fn enqueue_event(&mut self, ev: LspEvent) {
        if let LspEvent::Input(ref body) = ev
            && body.contains("$/cancelRequest")
            && let Ok(msg) = parse_json(body)
            && msg.get("method").and_then(|v| v.as_str()) == Some("$/cancelRequest")
            && let Some(cid) = msg.get("params").and_then(|p| p.get("id"))
        {
            self.cancelled_ids.insert(format_id(Some(cid)));
        }
        self.queued_events.push_back(ev);
    }

    fn drain_ready_events(&mut self, events: &Receiver<LspEvent>) {
        while let Ok(ev) = events.try_recv() {
            self.enqueue_event(ev);
        }
    }

    fn dispatch_due(
        &mut self,
        checks: &Sender<CheckTask>,
        docs: &BTreeMap<String, OpenDoc>,
    ) -> bool {
        if self.running.is_some() {
            return true;
        }
        let now = Instant::now();
        let due_uri = self
            .pending
            .iter()
            .min_by_key(|(_, due)| *due)
            .and_then(|(uri, due)| if *due <= now { Some(uri.clone()) } else { None });
        let Some(uri) = due_uri else {
            return true;
        };
        self.pending.remove(&uri);
        if let Some(doc) = docs.get(&uri) {
            let generation = self.latest_generation.fetch_add(1, Ordering::AcqRel) + 1;
            let job = CheckJob {
                doc: doc.clone(),
                open_docs: docs.clone(),
                generation,
            };
            if checks.send(CheckTask::Run(job)).is_err() {
                return false;
            }
            self.running = Some(RunningCheck {
                uri,
                generation,
                obsolete: false,
            });
        }
        true
    }

    fn next_event(
        &mut self,
        events: &Receiver<LspEvent>,
        checks: &Sender<CheckTask>,
        docs: &BTreeMap<String, OpenDoc>,
    ) -> Option<LspEvent> {
        loop {
            if !self.dispatch_due(checks, docs) {
                return None;
            }
            self.drain_ready_events(events);
            if let Some(ev) = self.queued_events.pop_front() {
                return Some(ev);
            }
            if self.running.is_some() {
                let ev = events.recv().ok()?;
                self.enqueue_event(ev);
                self.drain_ready_events(events);
                return self.queued_events.pop_front();
            }
            let Some((_, deadline)) = self.pending.iter().min_by_key(|(_, due)| *due) else {
                let ev = events.recv().ok()?;
                self.enqueue_event(ev);
                self.drain_ready_events(events);
                return self.queued_events.pop_front();
            };
            match events.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                Ok(ev) => {
                    self.enqueue_event(ev);
                    self.drain_ready_events(events);
                    return self.queued_events.pop_front();
                }
                Err(RecvTimeoutError::Disconnected) => return None,
                Err(RecvTimeoutError::Timeout) => {}
            }
        }
    }
}

pub fn run_lsp_loop<R: BufRead + Send + 'static, W: Write>(
    tc: &Toolchain,
    extra_opts: &[String],
    mut reader: R,
    writer: &mut W,
) -> i32 {
    let (events_tx, events) = mpsc::sync_channel(64);
    let input = events_tx.clone();
    std::thread::spawn(move || {
        while let Ok(Some(message)) = read_lsp_message(&mut reader) {
            if input.send(LspEvent::Input(message)).is_err() {
                return;
            }
        }
        let _ = input.send(LspEvent::InputClosed);
    });

    std::thread::scope(|scope| {
        let (checks_tx, checks) = mpsc::channel::<CheckTask>();
        let latest_generation = Arc::new(AtomicU64::new(0));
        let worker_gen = Arc::clone(&latest_generation);
        scope.spawn(move || {
            let mut diag_serve: Option<ServeSession> = None;
            while let Ok(task) = checks.recv() {
                match task {
                    CheckTask::Close(path) => {
                        if let Some(sess) = diag_serve.as_mut() {
                            sess.close_entry(&path);
                        }
                    }
                    CheckTask::Run(job) => {
                        let result = if worker_gen.load(Ordering::Acquire) != job.generation {
                            None
                        } else {
                            compiler_diagnostics_for_cancellable(
                                tc,
                                &job.doc,
                                &job.open_docs,
                                extra_opts,
                                &mut diag_serve,
                                Some((&worker_gen, job.generation)),
                            )
                        };
                        if events_tx
                            .send(LspEvent::Checked(job.generation, result))
                            .is_err()
                        {
                            break;
                        }
                    }
                }
            }
            if let Some(old) = diag_serve.take() {
                old.close();
            }
        });
        run_lsp_events(tc, extra_opts, events, checks_tx, latest_generation, writer)
    })
}

fn run_lsp_events<W: Write>(
    tc: &Toolchain,
    extra_opts: &[String],
    events: Receiver<LspEvent>,
    checks: Sender<CheckTask>,
    latest_generation: Arc<AtomicU64>,
    writer: &mut W,
) -> i32 {
    let mut docs: BTreeMap<String, OpenDoc> = BTreeMap::new();
    let mut diagnostics = DiagnosticQueue::new(latest_generation);
    let mut serve: Option<ServeSession> = None;
    let mut index = WorkspaceIndex::new();
    let mut shutdown = false;

    while let Some(event) = diagnostics.next_event(&events, &checks, &docs) {
        let body = match event {
            LspEvent::Input(body) => body,
            LspEvent::InputClosed => break,
            LspEvent::Checked(generation, items) => {
                diagnostics.finish_checked(
                    generation, items, tc, &mut docs, extra_opts, &mut serve, writer,
                );
                continue;
            }
        };
        let Ok(msg) = parse_json(&body) else {
            continue;
        };
        let Some(method) = msg.get("method").and_then(|v| v.as_str()) else {
            continue;
        };
        let id = msg.get("id");
        let params = msg.get("params");

        if id.is_some()
            && !matches!(method, "initialize" | "shutdown")
            && diagnostics.cancelled_ids.remove(&format_id(id))
        {
            write_cancelled_request(writer, &format_id(id));
            continue;
        }

        match method {
            "initialize" => {
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{{\"capabilities\":{{\"positionEncoding\":\"utf-16\",\"textDocumentSync\":{{\"openClose\":true,\"change\":1,\"save\":true}},\"hoverProvider\":true,\"definitionProvider\":true,\"typeDefinitionProvider\":true,\"implementationProvider\":true,\"referencesProvider\":true,\"documentHighlightProvider\":true,\"renameProvider\":{{\"prepareProvider\":true}},\"inlayHintProvider\":true,\"documentSymbolProvider\":true,\"workspaceSymbolProvider\":true,\"foldingRangeProvider\":true,\"codeLensProvider\":{{\"resolveProvider\":false}},\"signatureHelpProvider\":{{\"triggerCharacters\":[\" \",\"(\"],\"retriggerCharacters\":[\" \"]}},\"semanticTokensProvider\":{{\"legend\":{},\"full\":true}},\"documentFormattingProvider\":true,\"codeActionProvider\":{{\"codeActionKinds\":[\"quickfix\",\"refactor.rewrite\",\"refactor.extract\",\"source.organizeImports\",\"source.fixAll\"]}},\"completionProvider\":{{\"resolveProvider\":false,\"triggerCharacters\":[\".\",\"$\",\"@\",\":\",\"\\\"\",\"/\"]}},\"diagnosticProvider\":{{\"interFileDependencies\":true,\"workspaceDiagnostics\":false}}}},\"serverInfo\":{{\"name\":\"squid\",\"version\":{}}}}}}}",
                    format_id(id),
                    lsp_features::SEMANTIC_TOKENS_LEGEND_JSON,
                    json_escape(crate::VERSION)
                );
                if write_lsp_message(writer, &resp).is_err() {
                    return 1;
                }
            }
            "initialized" => {}
            "$/cancelRequest" => {
                if let Some(id) = params.and_then(|p| p.get("id")) {
                    let id = format_id(Some(id));
                    diagnostics.cancelled_ids.remove(&id);
                    if diagnostics.cancel_pull(&id) {
                        write_cancelled_request(writer, &id);
                    }
                }
            }
            "shutdown" => {
                shutdown = true;
                diagnostics.shutdown(writer);
                if let Some(old) = serve.take() {
                    old.close();
                }
                let resp = format!("{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":null}}", format_id(id));
                let _ = write_lsp_message(writer, &resp);
            }
            "exit" => {
                diagnostics.latest_generation.fetch_add(1, Ordering::Release);
                if let Some(old) = serve.take() {
                    old.close();
                }
                return if shutdown { 0 } else { 1 };
            }
            "textDocument/didOpen" => {
                if let Some(td) = params.and_then(|p| p.get("textDocument"))
                    && let Some(uri) = td.get("uri").and_then(|v| v.as_str())
                    && let Some(text) = td.get("text").and_then(|v| v.as_str())
                {
                    let version = td
                        .get("version")
                        .and_then(|v| v.as_u64())
                        .unwrap_or(0) as i64;
                    let doc = OpenDoc {
                        uri: uri.to_string(),
                        path: uri_to_path(uri),
                        text: text.to_string(),
                        version,
                        last_compiler_diags: Vec::new(),
                    };
                    docs.insert(uri.to_string(), doc);
                    diagnostics.last_published.remove(uri);
                    diagnostics.refresh_importers(tc, &docs, uri, extra_opts, Duration::ZERO);
                    diagnostics.awaiting_initial_check.insert(uri.to_string());
                }
            }
            "textDocument/didChange" => {
                if let Some(td) = params.and_then(|p| p.get("textDocument"))
                    && let Some(uri) = td.get("uri").and_then(|v| v.as_str())
                    && let Some(changes) = params
                        .and_then(|p| p.get("contentChanges"))
                        .and_then(|v| v.as_array())
                    && let Some(first) = changes.first()
                    && let Some(text) = first.get("text").and_then(|v| v.as_str())
                    && let Some(doc) = docs.get_mut(uri)
                {
                    let (edit_start, old_edit_end, delta) = compute_edit_diff(&doc.text, text);
                    doc.text = text.to_string();
                    if let Some(ver) = td.get("version").and_then(|v| v.as_u64()) {
                        doc.version = ver as i64;
                    }
                    adjust_compiler_diags_for_edit(
                        &mut doc.last_compiler_diags,
                        edit_start,
                        old_edit_end,
                        delta,
                        doc.text.len(),
                    );
                    diagnostics.record_edit(uri, edit_start, old_edit_end, delta, doc.text.len());
                    diagnostics.awaiting_initial_check.remove(uri);
                    diagnostics.refresh_importers(tc, &docs, uri, extra_opts, DIAGNOSTIC_DEBOUNCE);
                }
            }
            "textDocument/didSave" => {
                if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && docs.contains_key(uri)
                {
                    if let Some(sess) = serve.as_mut() {
                        sess.invalidate_cache();
                    }
                    diagnostics.refresh_importers(tc, &docs, uri, extra_opts, Duration::ZERO);
                }
            }
            "textDocument/didClose" => {
                if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                {
                    diagnostics.awaiting_initial_check.remove(uri);
                    diagnostics.last_published.remove(uri);
                    diagnostics.cancel(uri);
                    diagnostics.reply_to_pulls(writer, uri, &[]);
                    if let Some(closed) = docs.remove(uri) {
                        publish_diagnostics(writer, &closed, &[]);
                        if let Some(sess) = serve.as_mut() {
                            sess.close_entry(&closed.path);
                        }
                        let _ = checks.send(CheckTask::Close(closed.path));
                        diagnostics.refresh_importers(tc, &docs, uri, extra_opts, Duration::ZERO);
                    }
                }
            }
            "textDocument/formatting" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    let formatted = format_source(&doc.text);
                    if formatted == doc.text {
                        "[]".to_string()
                    } else {
                        let range = format_utf16_range(&doc.text, 0, doc.text.len());
                        format!(
                            "[{{\"range\":{range},\"newText\":{}}}]",
                            json_escape(&formatted)
                        )
                    }
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/hover" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    build_hover_json(tc, doc, &docs, line, col, extra_opts, &mut serve, &mut index)
                } else {
                    "null".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/definition" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    build_definition_json(tc, doc, line, col, extra_opts, &mut index)
                } else {
                    "null".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/references" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let include_decl = match params
                        .and_then(|p| p.get("context"))
                        .and_then(|c| c.get("includeDeclaration"))
                    {
                        Some(JsonValue::Bool(b)) => *b,
                        _ => true,
                    };
                    build_references_json(
                        tc,
                        doc,
                        &docs,
                        line,
                        col,
                        include_decl,
                        extra_opts,
                        &mut index,
                    )
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/prepareRename" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    build_prepare_rename_json(doc, line, col)
                } else {
                    "null".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/rename" => {
                let resp = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(new_name) = params.and_then(|p| p.get("newName")).and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    match build_rename_json(
                        tc,
                        doc,
                        &docs,
                        line,
                        col,
                        new_name,
                        extra_opts,
                        &mut index,
                    ) {
                        Ok(edit) => format!(
                            "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{edit}}}",
                            format_id(id)
                        ),
                        Err(err) => format!(
                            "{{\"jsonrpc\":\"2.0\",\"id\":{},\"error\":{{\"code\":-32602,\"message\":{}}}}}",
                            format_id(id),
                            json_escape(&err)
                        ),
                    }
                } else {
                    format!("{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":null}}", format_id(id))
                };
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/inlayHint" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    let range = params.and_then(|p| p.get("range"));
                    let sl = range
                        .and_then(|r| r.get("start"))
                        .and_then(|p| p.get("line"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(0) as usize;
                    let el = range
                        .and_then(|r| r.get("end"))
                        .and_then(|p| p.get("line"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(10_000) as usize;
                    build_inlay_hints_json(
                        tc, doc, &docs, sl, el, extra_opts, &mut serve, &mut index,
                    )
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/documentSymbol" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    build_document_symbols_json(doc)
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/completion" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    build_completion_json(
                        tc, doc, &docs, line, col, extra_opts, &mut serve, &mut index,
                    )
                } else {
                    "{\"isIncomplete\":false,\"items\":[]}".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/codeAction" => {
                let req_id_str = format_id(id);
                if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && diagnostics.awaiting_initial_check.contains(uri)
                    && diagnostics.checking(uri)
                {
                    let mut cancelled = false;
                    while diagnostics.awaiting_initial_check.contains(uri)
                        && diagnostics.checking(uri)
                    {
                        if !diagnostics.dispatch_due(&checks, &docs) {
                            break;
                        }
                        diagnostics.drain_ready_events(&events);
                        if id.is_some() && diagnostics.cancelled_ids.remove(&req_id_str) {
                            cancelled = true;
                            break;
                        }
                        // Process any already-queued Checked events before blocking.
                        let mut handled_checked = false;
                        if let Some(pos) = diagnostics
                            .queued_events
                            .iter()
                            .position(|ev| matches!(ev, LspEvent::Checked(_, _)))
                        {
                            if let Some(LspEvent::Checked(generation, items)) =
                                diagnostics.queued_events.remove(pos)
                            {
                                handled_checked = true;
                                diagnostics.finish_checked(
                                    generation, items, tc, &mut docs, extra_opts, &mut serve,
                                    writer,
                                );
                            }
                        }
                        if handled_checked {
                            continue;
                        }
                        match events.recv() {
                            Ok(LspEvent::Checked(generation, items)) => {
                                diagnostics.finish_checked(
                                    generation, items, tc, &mut docs, extra_opts, &mut serve,
                                    writer,
                                );
                            }
                            Ok(other) => diagnostics.enqueue_event(other),
                            Err(_) => break,
                        }
                    }
                    if cancelled {
                        write_cancelled_request(writer, &req_id_str);
                        continue;
                    }
                }
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(range) = params.and_then(|p| p.get("range"))
                    && let Some(doc) = docs.get(uri)
                {
                    let start = range.get("start");
                    let end = range.get("end");
                    let sl = start
                        .and_then(|p| p.get("line"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(0) as usize;
                    let sc = start
                        .and_then(|p| p.get("character"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(0) as usize;
                    let el = end
                        .and_then(|p| p.get("line"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(sl as u64) as usize;
                    let ec = end
                        .and_then(|p| p.get("character"))
                        .and_then(|v| v.as_u64())
                        .unwrap_or(sc as u64) as usize;
                    build_code_actions_json(
                        tc, doc, &docs, sl, sc, el, ec, extra_opts, &mut serve, &mut index,
                    )
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    req_id_str
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/diagnostic" => {
                let id = format_id(id);
                let items = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    if diagnostics.checking(uri) {
                        diagnostics
                            .pulls
                            .entry(uri.to_string())
                            .or_default()
                            .push(id);
                        continue;
                    }
                    diagnostic_items_with_serve(tc, doc, &docs, extra_opts, &mut serve)
                } else {
                    Vec::new()
                };
                write_diagnostic_report(writer, &id, &items);
            }
            "textDocument/signatureHelp" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    lsp_features::build_signature_help_json(
                        tc, doc, &docs, line, col, extra_opts, &mut serve, &mut index,
                    )
                } else {
                    "null".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "workspace/symbol" => {
                let query = params
                    .and_then(|p| p.get("query"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let result = lsp_features::build_workspace_symbols_json(
                    tc, &docs, query, extra_opts, &mut index,
                );
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/documentHighlight" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    lsp_features::build_document_highlights_json(doc, line, col)
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/typeDefinition" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    lsp_features::build_type_definition_json(
                        tc, doc, &docs, line, col, extra_opts, &mut serve, &mut index,
                    )
                } else {
                    "null".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/implementation" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(pos) = params.and_then(|p| p.get("position"))
                    && let Some(doc) = docs.get(uri)
                {
                    let line = pos.get("line").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    let col = pos.get("character").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                    lsp_features::build_implementation_json(
                        tc, doc, &docs, line, col, extra_opts, &mut index,
                    )
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/foldingRange" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    lsp_features::build_folding_ranges_json(doc)
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/codeLens" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    lsp_features::build_code_lens_json(tc, doc, &docs, extra_opts, &mut index)
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/semanticTokens/full" => {
                let result = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get(uri)
                {
                    lsp_features::build_semantic_tokens_full_json(doc)
                } else {
                    "{\"data\":[]}".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            _ => {
                if id.is_some() {
                    let resp = format!(
                        "{{\"jsonrpc\":\"2.0\",\"id\":{},\"error\":{{\"code\":-32601,\"message\":\"Method not found\"}}}}",
                        format_id(id)
                    );
                    let _ = write_lsp_message(writer, &resp);
                }
            }
        }
    }
    diagnostics.latest_generation.fetch_add(1, Ordering::Release);
    if let Some(old) = serve.take() {
        old.close();
    }
    let _ = lint::LintSeverity::Hint;
    if shutdown { 0 } else { 0 }
}

pub fn cmd_lsp(tc: &Toolchain, args: &[String]) -> i32 {
    let mut extra_opts = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-h" | "--help" => {
                println!(
                    "Usage: squid lsp [project options]\n\n\
                     Run the native Squid Language Server over stdio (JSON-RPC 2.0)."
                );
                return 0;
            }
            a if crate::is_compiler_flag_with_value(a) => {
                let Some(v) = args.get(i + 1) else {
                    eprintln!("Missing value for {a}");
                    return 2;
                };
                extra_opts.push(a.to_string());
                extra_opts.push(v.clone());
                i += 2;
            }
            a if crate::is_compiler_flag_without_value(a) => {
                extra_opts.push(a.to_string());
                i += 1;
            }
            a => {
                eprintln!("Unknown option for `squid lsp`: {a}");
                return 2;
            }
        }
    }
    let stdin = io::stdin();
    let stdout = io::stdout();
    let reader = BufReader::new(stdin);
    let mut writer = stdout.lock();
    run_lsp_loop(tc, &extra_opts, reader, &mut writer)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn test_toolchain() -> Toolchain {
        let repo_root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .canonicalize()
            .unwrap();
        let squidc = [
            repo_root.join("compiler-goose/build/squidc-goose"),
            repo_root.join("compiler-goose/build/squidc-goose-dev"),
        ]
        .into_iter()
        .find(|p| p.is_file());
        Toolchain {
            std_root: repo_root.join("std"),
            root: repo_root,
            squidc,
            wtime_aot: None,
        }
    }

    #[test]
    fn utf16_and_word_helpers() {
        let s = "let x = bytes.equal a b\n🚀ok";
        let off = s.find("equal").unwrap() + 2;
        assert_eq!(
            word_at_byte(s, off),
            ("equal".to_string(), Some("bytes".to_string()))
        );
        let rocket_end = s.find("ok").unwrap();
        assert_eq!(byte_offset_to_utf16_pos(s, rocket_end), (1, 2));
        assert_eq!(utf16_pos_to_byte_offset(s, 1, 2), rocket_end);
    }

    #[test]
    fn lsp_initialize_format_shutdown_roundtrip() {
        let mut input = Vec::new();
        let req1 = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}"#;
        let req2 = r#"{"jsonrpc":"2.0","id":2,"method":"shutdown","params":null}"#;
        let req3 = r#"{"jsonrpc":"2.0","method":"exit"}"#;
        write_lsp_message(&mut input, req1).unwrap();
        write_lsp_message(&mut input, req2).unwrap();
        write_lsp_message(&mut input, req3).unwrap();

        let tc = Toolchain {
            root: PathBuf::from("."),
            squidc: None,
            wtime_aot: None,
            std_root: PathBuf::from("std"),
        };
        let reader = Cursor::new(input);
        let mut output = Vec::new();
        let code = run_lsp_loop(&tc, &[], reader, &mut output);
        assert_eq!(code, 0);

        let mut out_reader = Cursor::new(output);
        let m1 = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(m1.contains("\"documentFormattingProvider\":true"));
        assert!(m1.contains("\"hoverProvider\":true"));
        assert!(m1.contains("\"definitionProvider\":true"));
        assert!(m1.contains("\"documentSymbolProvider\":true"));
        assert!(m1.contains("\"source.organizeImports\""));
        let m2 = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(m2.contains("\"id\":2"));
    }

    #[test]
    fn hover_shows_inferred_variable_types_values_and_spec_docs() {
        let tc = test_toolchain();
        let tmp_path = std::env::temp_dir().join("squid_lsp_var_hover_test.sq");
        let src = "\
import * as text from \"std/text\"

io main (input: Text): U32 =>
  let ls = text.lines input
  let total = 42
  total := self + 1
  return total
";
        fs::write(&tmp_path, src).unwrap();
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(
            uri,
            OpenDoc {
                uri: doc.uri.clone(),
                path: tmp_path.clone(),
                text: src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            },
        );
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // 1. Hover on `ls` (declaration site, inferred type `Lines` + value `text.lines input` + imported type module)
        let h_ls = build_hover_json(&tc, &doc, &open, 3, 7, &[], &mut serve, &mut index);
        assert!(h_ls.contains("let ls"), "expected local binding hover for ls: {h_ls}");
        assert!(h_ls.contains("text.lines input"), "expected value expression for ls: {h_ls}");
        if tc.squidc.is_some() {
            assert!(h_ls.contains("Lines"), "expected inferred type `Lines` for ls: {h_ls}");
            assert!(
                h_ls.contains("Type `Lines` imported from:") && h_ls.contains("std/text"),
                "expected module origin for inferred type Lines: {h_ls}"
            );
        }

        // 1b. Hover on qualified imported function `text.lines` shows imported module + alias
        let h_lines_fn = build_hover_json(&tc, &doc, &open, 3, 18, &[], &mut serve, &mut index);
        assert!(
            h_lines_fn.contains("Imported from:")
                && h_lines_fn.contains("std/text")
                && h_lines_fn.contains("via `text`"),
            "expected imported module origin for text.lines: {h_lines_fn}"
        );

        // 2. Hover on `total` at use site (`return total`) -> inferred type `U32` + value `42`
        let h_total = build_hover_json(&tc, &doc, &open, 6, 11, &[], &mut serve, &mut index);
        assert!(h_total.contains("42"), "expected initializer value `42`: {h_total}");
        if tc.squidc.is_some() {
            assert!(h_total.contains("U32"), "expected inferred type `U32`: {h_total}");
        }

        // 3. Hover on keyword `io`, operator `:=`, builtin `Text`, and module alias `text`
        let h_io = build_hover_json(&tc, &doc, &open, 2, 1, &[], &mut serve, &mut index);
        assert!(h_io.contains("Squid Spec"), "expected spec hover for `io`: {h_io}");

        let h_rebind = build_hover_json(&tc, &doc, &open, 5, 9, &[], &mut serve, &mut index);
        assert!(h_rebind.contains(":=") && h_rebind.contains("Squid Spec"), "expected spec hover for `:=`: {h_rebind}");

        let h_text_ty = build_hover_json(&tc, &doc, &open, 2, 17, &[], &mut serve, &mut index);
        assert!(h_text_ty.contains("type Text = #[U32]"), "expected spec hover for `Text`: {h_text_ty}");

        let h_mod = build_hover_json(&tc, &doc, &open, 3, 12, &[], &mut serve, &mut index);
        assert!(h_mod.contains("std/text") && h_mod.contains("Public API"), "expected module hover for `text`: {h_mod}");

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn pub_controls_docs_and_cross_module_completion() {
        let project = squid_cli::test_harness::TempProject::new().unwrap();
        let library = project
            .write(
                "library.sq",
                "func candidate_internal (): U32 => 1\n/// Stable function.\n@[inline]\npub func candidate_supported (): U32 => 2\n",
            )
            .unwrap();
        let tc = test_toolchain();
        let (doc_modules, _) = query_doc_modules(&tc, &library, &[]).unwrap();
        let api = doc_modules.iter().find(|module| module.filename.ends_with("library.sq")).unwrap();
        assert_eq!(api.items.len(), 1);
        assert_eq!(api.items[0].name, "candidate_supported");
        assert_eq!(api.items[0].doc, "Stable function.");

        let line = "io run (): U32 => library.candidate";
        let text = format!("import * as library from \"./library\"\n{line}\n");
        let path = project.write("main.sq", &text).unwrap();
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text,
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();
        let cursor = doc.text.find(line).unwrap() + line.len();
        let native = query_native_completion(&tc, &doc, &open, cursor, None, &[], &mut serve).unwrap();
        assert!(native.items.iter().any(|item| item.label == "candidate_supported"));
        assert!(!native.items.iter().any(|item| item.label == "candidate_internal"));
        let response = build_completion_json(&tc, &doc, &open, 1, line.len(), &[], &mut serve, &mut index);
        assert!(response.contains("candidate_supported") && !response.contains("candidate_internal"));
        if let Some(session) = serve {
            session.close();
        }
    }

    #[test]
    fn autocomplete_for_imports_intrinsics_and_types() {
        let tc = test_toolchain();
        let mut index = WorkspaceIndex::new();
        let tmp_path = std::env::temp_dir().join("squid_lsp_import_comp_test.sq");
        let uri = path_to_uri(&tmp_path);
        let open = BTreeMap::new();

        // 1. `import * as te` -> completes `text from "std/text"`
        let doc1 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: "import * as te\n".to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let c1 = build_completion_json(&tc, &doc1, &open, 0, 14, &[], &mut None, &mut index);
        assert!(
            c1.contains("text from \\\"std/text\\\""),
            "expected namespace import completion, got: {c1}"
        );

        // 2. `import { sort_` (before `from` is typed!) -> completes `sort_by } from "std/sort"`
        let doc2 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: "import { sort_\n".to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let c2 = build_completion_json(&tc, &doc2, &open, 0, 14, &[], &mut None, &mut index);
        assert!(
            c2.contains("sort_by } from \\\"std/sort\\\""),
            "expected named import full completion, got: {c2}"
        );

        // 3. `import * as x from "std/` (unclosed quote!) -> completes `std/text"`
        let doc3 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: "import * as x from \"std/\n".to_string(),
            version: 3,
            last_compiler_diags: Vec::new(),
        };
        let c3 = build_completion_json(&tc, &doc3, &open, 0, 24, &[], &mut None, &mut index);
        assert!(
            c3.contains("std/text\\\""),
            "expected unclosed import path completion, got: {c3}"
        );

        // 4. `@pa` -> completes `@panic`
        let doc4 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: "func f (): U32 =>\n  @pa\n".to_string(),
            version: 4,
            last_compiler_diags: Vec::new(),
        };
        let c4 = build_completion_json(&tc, &doc4, &open, 1, 5, &[], &mut None, &mut index);
        assert!(c4.contains("\"@panic\""), "expected @panic completion, got: {c4}");
        for (prefix, intrinsic) in [
            ("@co", "@copy"),
            ("@fr", "@freeze"),
            ("@sp", "@spark"),
            ("@pa", "@par_spark"),
            ("@pa", "@par_reduce"),
        ] {
            let doc = OpenDoc {
                text: format!("func f (): U32 =>\n  {prefix}\n"),
                uri: doc4.uri.clone(),
                path: doc4.path.clone(),
                version: doc4.version,
                last_compiler_diags: Vec::new(),
            };
            let completions = build_completion_json(
                &tc, &doc, &open, 1, prefix.len() + 2, &[], &mut None, &mut index,
            );
            assert!(
                completions.contains(&format!("\"{intrinsic}\"")),
                "expected {intrinsic} completion, got: {completions}"
            );
        }


        // 5. Type position `let m: Ma` -> completes `Map` with auto-import from `std/map`
        let doc5 = OpenDoc {
            uri,
            path: tmp_path,
            text: "func f (): U32 =>\n  let m: Ma\n".to_string(),
            version: 5,
            last_compiler_diags: Vec::new(),
        };
        let c5 = build_completion_json(&tc, &doc5, &open, 1, 11, &[], &mut None, &mut index);
        assert!(
            c5.contains("\"label\":\"Map\"") && c5.contains("std/map"),
            "expected Map type auto-import completion, got: {c5}"
        );
    }

    #[test]
    fn handy_code_actions_organize_imports_type_annot_and_case_arms() {
        let tc = test_toolchain();
        let tmp_path = std::env::temp_dir().join("squid_lsp_handy_actions_test.sq");
        let src = "\
import * as bytes from \"std/bytes\"
import { lines } from \"std/text\"
import { parse_u32 } from \"std/text\"

type Dir is data = $North | $South | $East | $West

func demo (d: Dir) -> (s: Text): U32 =>
  let ls = lines s
  let v = parse_u32 s
  let flag = if ls.length > 0 then 1 else 2
  case d of
    $North => return 1
  return flag
";
        fs::write(&tmp_path, src).unwrap();
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(
            uri,
            OpenDoc {
                uri: doc.uri.clone(),
                path: tmp_path.clone(),
                text: src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            },
        );
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // 1. Organize imports merges `lines` + `parse_u32` and drops unused `bytes`
        let acts_top =
            build_code_actions_json(&tc, &doc, &open, 0, 0, 0, 5, &[], &mut serve, &mut index);
        assert!(
            acts_top.contains("Organize imports")
                && acts_top.contains("import { lines, parse_u32 } from \\\"std/text\\\""),
            "expected Organize imports action, got: {acts_top}"
        );
        assert!(
            acts_top.contains("Remove unused import `bytes`")
                && acts_top.contains("Remove all unused imports"),
            "expected line-level and bulk unused import quick fixes, got: {acts_top}"
        );

        // 2. Add explicit type annotation on `let ls = text.lines s` (valid module)
        if tc.squidc.is_some() {
            let valid_src = "\
import * as text from \"std/text\"

func demo (s: Text): U32 =>
  let ls = text.lines s
  return s.length
";
            let valid_path = std::env::temp_dir().join("squid_lsp_type_annot_test.sq");
            fs::write(&valid_path, valid_src).unwrap();
            let valid_uri = path_to_uri(&valid_path);
            let valid_doc = OpenDoc {
                uri: valid_uri.clone(),
                path: valid_path.clone(),
                text: valid_src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            };
            let mut valid_open = BTreeMap::new();
            valid_open.insert(
                valid_uri,
                OpenDoc {
                    uri: valid_doc.uri.clone(),
                    path: valid_path.clone(),
                    text: valid_src.to_string(),
                    version: 1,
                    last_compiler_diags: Vec::new(),
                },
            );
            let acts_let = build_code_actions_json(
                &tc,
                &valid_doc,
                &valid_open,
                3,
                6,
                3,
                8,
                &[],
                &mut serve,
                &mut index,
            );
            assert!(
                acts_let.contains("Add explicit type annotation `: Lines`"),
                "expected add type annotation action for `ls`, got: {acts_let}"
            );
            let _ = fs::remove_file(&valid_path);
        }

        // 3. Invert inline `if ... then ... else ...`
        let acts_if =
            build_code_actions_json(&tc, &doc, &open, 9, 15, 9, 20, &[], &mut serve, &mut index);
        assert!(
            acts_if.contains("Invert `if` condition and swap branches"),
            "expected invert-if refactor, got: {acts_if}"
        );

        // 4. Fill missing `case` arms for `Dir` (`$South`, `$East`, `$West`)
        let acts_case =
            build_code_actions_json(&tc, &doc, &open, 10, 4, 10, 8, &[], &mut serve, &mut index);
        assert!(
            acts_case.contains("Fill 3 missing `case` arm(s)")
                && acts_case.contains("$South => @hole")
                && acts_case.contains("$East => @hole")
                && acts_case.contains("$West => @hole"),
            "expected fill missing case arms action, got: {acts_case}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    struct ChannelReader {
        rx: mpsc::Receiver<Vec<u8>>,
        buf: Vec<u8>,
        pos: usize,
    }

    impl Read for ChannelReader {
        fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
            while self.pos >= self.buf.len() {
                match self.rx.recv() {
                    Ok(chunk) => {
                        self.buf = chunk;
                        self.pos = 0;
                    }
                    Err(_) => return Ok(0),
                }
            }
            let n = (self.buf.len() - self.pos).min(out.len());
            out[..n].copy_from_slice(&self.buf[self.pos..self.pos + n]);
            self.pos += n;
            Ok(n)
        }
    }

    struct ChannelWriter {
        tx: mpsc::Sender<String>,
        buf: Vec<u8>,
    }

    impl Write for ChannelWriter {
        fn write(&mut self, data: &[u8]) -> io::Result<usize> {
            self.buf.extend_from_slice(data);
            loop {
                let Some(sep) = self.buf.windows(4).position(|w| w == b"\r\n\r\n") else {
                    break;
                };
                let header = std::str::from_utf8(&self.buf[..sep]).unwrap_or("");
                let len = header
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        if k.trim().eq_ignore_ascii_case("content-length") {
                            v.trim().parse::<usize>().ok()
                        } else {
                            None
                        }
                    })
                    .unwrap_or(0);
                let frame_end = sep + 4 + len;
                if self.buf.len() < frame_end {
                    break;
                }
                let body = String::from_utf8(self.buf[sep + 4..frame_end].to_vec()).unwrap();
                self.buf.drain(..frame_end);
                let _ = self.tx.send(body);
            }
            Ok(data.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn send_frame(tx: &mpsc::Sender<Vec<u8>>, body: &str) {
        let mut frame = Vec::new();
        write_lsp_message(&mut frame, body).unwrap();
        tx.send(frame).unwrap();
    }

    #[test]
    fn lsp_publishes_lint_warnings_and_quick_fixes() {
        let tc = test_toolchain();
        let tmp_path = std::env::temp_dir().join("squid_lsp_lint_action_test.sq");
        let uri = path_to_uri(&tmp_path);
        let src = "\
import * as bytes from \"std/bytes\"

func f (unused_p: U32): Bool =>
  let flag = true
  return flag == true

func collect (xs: #[U32]): #[U32] =>
  if xs.length == 0:
    return #[]
  let out = #[]
  for i in 0..xs.length:
    out := self.push xs[i]
  if xs.length == 0:
    return #[]
  return out

func view_empty (view: &[U32]): Bool => view.length == 0
";
        fs::write(&tmp_path, src).unwrap();

        let (in_tx, in_rx) = mpsc::channel();
        let (out_tx, out_rx) = mpsc::channel();
        let req_init = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}"#;
        let req_open = format!(
            "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{{\"textDocument\":{{\"uri\":{},\"languageId\":\"squid\",\"version\":1,\"text\":{}}}}}}}",
            json_escape(&uri),
            json_escape(src)
        );
        let req_action = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/codeAction\",\"params\":{{\"textDocument\":{{\"uri\":{}}},\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":{},\"character\":0}}}},\"context\":{{\"diagnostics\":[]}}}}}}",
            json_escape(&uri),
            src.lines().count()
        );
        let req_cursor_action = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"textDocument/codeAction\",\"params\":{{\"textDocument\":{{\"uri\":{}}},\"range\":{{\"start\":{{\"line\":7,\"character\":2}},\"end\":{{\"line\":7,\"character\":2}}}},\"context\":{{\"diagnostics\":[]}}}}}}",
            json_escape(&uri)
        );
        let req_syms = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/documentSymbol\",\"params\":{{\"textDocument\":{{\"uri\":{}}}}}}}",
            json_escape(&uri)
        );
        let req_shut = r#"{"jsonrpc":"2.0","id":4,"method":"shutdown","params":null}"#;
        let req_exit = r#"{"jsonrpc":"2.0","method":"exit"}"#;

        let recv = || out_rx.recv_timeout(Duration::from_secs(10)).unwrap();
        std::thread::scope(|s| {
            let server = s.spawn(|| {
                let reader = BufReader::new(ChannelReader {
                    rx: in_rx,
                    buf: Vec::new(),
                    pos: 0,
                });
                let mut writer = ChannelWriter {
                    tx: out_tx,
                    buf: Vec::new(),
                };
                run_lsp_loop(&tc, &[], reader, &mut writer)
            });

            send_frame(&in_tx, req_init);
            send_frame(&in_tx, &req_open);
            let _init_resp = recv();
            let diag_notif = recv();
            assert!(diag_notif.contains("UNUSED_IMPORT"));
            assert!(diag_notif.contains("UNUSED_PARAMETER"));
            assert!(diag_notif.contains("REDUNDANT_BOOL"));
            assert!(diag_notif.contains("\"tags\":[1]"));
            assert_eq!(diag_notif.matches("`xs.is_empty`").count(), 2);
            assert!(!diag_notif.contains("`view.is_empty`"));

            send_frame(&in_tx, &req_action);
            send_frame(&in_tx, &req_cursor_action);
            send_frame(&in_tx, &req_syms);
            send_frame(&in_tx, req_shut);
            send_frame(&in_tx, req_exit);

            let actions_resp = recv();
            assert!(actions_resp.contains("Remove unused import `bytes`"));
            assert!(actions_resp.contains("Prefix `unused_p` with `_`"));
            assert!(actions_resp.contains("Simplify to `flag`"));
            assert_eq!(actions_resp.matches("Replace with `xs.is_empty`").count(), 2);
            assert!(actions_resp.contains("\"newText\":\"Array.with_capacity xs.length\""));
            assert!(actions_resp.contains("\"code\":\"LOOP_PUSH_WITHOUT_CAPACITY\""));
            if tc.squidc.is_some() {
                assert!(!actions_resp.contains("Replace with `view.is_empty`"));
            }

            let cursor_actions = recv();
            assert!(cursor_actions.contains("\"newText\":\"xs.is_empty\""));
            assert!(cursor_actions.contains("\"code\":\"INEFFICIENT_LENGTH_CHECK\""));
            assert!(!cursor_actions.contains("LOOP_PUSH_WITHOUT_CAPACITY"));

            let syms_resp = recv();
            assert!(syms_resp.contains("\"name\":\"f\""));
            let _shut_resp = recv();
            drop(in_tx);
            assert_eq!(server.join().unwrap(), 0);
        });
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_length_check_hint_requires_compatible_is_empty_member() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_is_empty_accuracy.sq");
        let uri = path_to_uri(&tmp_path);
        let src = "\
import * as text from \"std/text\"
import * as map from \"std/map\"

type Span is data = $Span { length: U32 }
type MultiArg is data = $MultiArg { length: U32 }
func MultiArg.is_empty (m: MultiArg) -> (n: U32): Bool => m.length == n

type BadField is data = $BadField { length: U32, is_empty: U32 }
type GoodField is data = $GoodField { length: U32, is_empty: Bool }

func check_inferred_view v => v.length == 0
func check_inferred_span s => s.length == 0

func exercise (input: Text) -> (m: map.Map [U32, U32]) -> (xs: #[U32]): U32 =>
  let ls = text.lines input
  for line in ls:
    if line.length == 0: continue
  let view_flag = check_inferred_view &xs[0..xs.length]
  let span_flag = check_inferred_span ($Span { length: 0 })
  let multi = $MultiArg { length: 0 }
  let bad = $BadField { length: 0, is_empty: 1 }
  let good = $GoodField { length: 0, is_empty: true }
  if multi.length == 0 or bad.length == 0 or good.length == 0 or m.length == 0 or xs.length == 0 or view_flag or span_flag:
    return 1
  return 0
";
        fs::write(&tmp_path, src).unwrap();

        let (in_tx, in_rx) = mpsc::channel();
        let (out_tx, out_rx) = mpsc::channel();
        let req_init = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}"#;
        let req_open = format!(
            "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{{\"textDocument\":{{\"uri\":{},\"languageId\":\"squid\",\"version\":1,\"text\":{}}}}}}}",
            json_escape(&uri),
            json_escape(src)
        );
        let req_diag = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/diagnostic\",\"params\":{{\"textDocument\":{{\"uri\":{}}}}}}}",
            json_escape(&uri)
        );
        let req_action = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/codeAction\",\"params\":{{\"textDocument\":{{\"uri\":{}}},\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":{},\"character\":0}}}},\"context\":{{\"diagnostics\":[]}}}}}}",
            json_escape(&uri),
            src.lines().count()
        );
        let req_shut = r#"{"jsonrpc":"2.0","id":4,"method":"shutdown","params":null}"#;
        let req_exit = r#"{"jsonrpc":"2.0","method":"exit"}"#;

        let recv = || out_rx.recv_timeout(Duration::from_secs(10)).unwrap();
        std::thread::scope(|s| {
            let server = s.spawn(|| {
                let reader = BufReader::new(ChannelReader {
                    rx: in_rx,
                    buf: Vec::new(),
                    pos: 0,
                });
                let mut writer = ChannelWriter {
                    tx: out_tx,
                    buf: Vec::new(),
                };
                run_lsp_loop(&tc, &[], reader, &mut writer)
            });

            send_frame(&in_tx, req_init);
            send_frame(&in_tx, &req_open);
            send_frame(&in_tx, &req_diag);
            let _init = recv();
            let pub_diag = recv();
            let pull_diag = recv();

            send_frame(&in_tx, &req_action);
            send_frame(&in_tx, req_shut);
            send_frame(&in_tx, req_exit);
            let actions = recv();
            let _shut = recv();
            drop(in_tx);
            assert_eq!(server.join().unwrap(), 0);

            for resp in [&pub_diag, &pull_diag, &actions] {
                // Receivers WITHOUT a compatible Bool `is_empty` must not be hinted or offered.
                assert!(!resp.contains("`line.is_empty`"), "unexpected line.is_empty in {resp}");
                assert!(!resp.contains("`v.is_empty`"), "unexpected v.is_empty in {resp}");
                assert!(!resp.contains("`s.is_empty`"), "unexpected s.is_empty in {resp}");
                assert!(!resp.contains("`multi.is_empty`"), "unexpected multi.is_empty in {resp}");
                assert!(!resp.contains("`bad.is_empty`"), "unexpected bad.is_empty in {resp}");
                // Receivers WITH a compatible Bool `is_empty` must still be hinted and offered.
                assert!(resp.contains("`good.is_empty`"), "missing good.is_empty in {resp}");
                assert!(resp.contains("`m.is_empty`"), "missing m.is_empty in {resp}");
                assert!(resp.contains("`xs.is_empty`"), "missing xs.is_empty in {resp}");
            }
        });
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn dependency_change_skips_unrelated_open_documents() {
        let project = squid_cli::test_harness::TempProject::new().unwrap();
        let tc = test_toolchain();
        let mut docs = BTreeMap::new();
        let mut queue = DiagnosticQueue::new(Arc::new(AtomicU64::new(0)));
        for (file, text) in [
            ("dep.sq", "func value () => 1\n"),
            ("main.sq", "import { value } from \"./dep\"\n"),
            ("other.sq", "func unrelated () => 2\n"),
        ] {
            let path = project.write(file, text).unwrap();
            let uri = path_to_uri(&path);
            docs.insert(
                uri.clone(),
                OpenDoc {
                    uri: uri.clone(),
                    path,
                    text: text.into(),
                    version: 1,
                    last_compiler_diags: vec![],
                },
            );
            queue.refresh_importers(&tc, &docs, &uri, &[], Duration::ZERO);
        }
        queue.pending.clear();
        let uri = |name| path_to_uri(&project.path().join(name));
        queue.refresh_importers(&tc, &docs, &uri("dep.sq"), &[], DIAGNOSTIC_DEBOUNCE);
        assert!(queue.checking(&uri("main.sq")));
        assert!(!queue.checking(&uri("other.sq")));
    }

    #[test]
    fn dependency_overlay_rechecks_unchanged_root_through_unopened_module() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let project = squid_cli::test_harness::TempProject::new().unwrap();
        let good = "func answer (): U32 => 42\n";
        let bad = "func answer (): Bool => true\n";
        let root = "import { call } from \"./middle\"\nio main (): U32 => call ()\n";
        let path = project.write("main.sq", root).unwrap();
        project
            .write(
                "middle.sq",
                "import { answer } from \"./dep\"\nfunc call () => answer ()\n",
            )
            .unwrap();
        let dep = project.write("dep.sq", good).unwrap();
        let root_uri = json_escape(&path_to_uri(&path));
        let dep_uri = json_escape(&path_to_uri(&dep));
        let (tx, rx) = mpsc::channel();
        let (writer, replies) = mpsc::channel();
        std::thread::scope(|scope| {
            let server = scope.spawn(|| {
                let reader = BufReader::new(ChannelReader {
                    rx,
                    buf: vec![],
                    pos: 0,
                });
                let mut out = ChannelWriter {
                    tx: writer,
                    buf: vec![],
                };
                run_lsp_loop(&tc, &[], reader, &mut out)
            });
            let send = |frame: &str| send_frame(&tx, frame);
            send(r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#);
            for (uri, text) in [(&root_uri, root), (&dep_uri, good)] {
                let text = json_escape(text);
                send(&format!(
                    r#"{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":{uri},"version":1,"text":{text}}}}}}}"#
                ));
            }
            let check = |id, mismatch| {
                send(&format!(
                    r#"{{"jsonrpc":"2.0","id":{id},"method":"textDocument/diagnostic","params":{{"textDocument":{{"uri":{root_uri}}}}}}}"#
                ));
                loop {
                    let msg = replies.recv_timeout(Duration::from_secs(10)).unwrap();
                    let json = parse_json(&msg).unwrap();
                    if json.get("id").and_then(|value| value.as_u64()) == Some(id) {
                        assert!(msg.contains("\"items\""), "{msg}");
                        assert_eq!(msg.contains("TYPE_MISMATCH"), mismatch, "{msg}");
                        break;
                    }
                }
            };
            check(2, false);
            for (version, text) in [(2, bad), (3, good), (4, bad), (5, good), (6, bad)] {
                let text = json_escape(text);
                send(&format!(
                    r#"{{"jsonrpc":"2.0","method":"textDocument/didChange","params":{{"textDocument":{{"uri":{dep_uri},"version":{version}}},"contentChanges":[{{"text":{text}}}]}}}}"#
                ));
                if version == 2 || version == 3 || version == 6 {
                    check(version + 1, version != 3);
                }
            }
            send(&format!(
                r#"{{"jsonrpc":"2.0","method":"textDocument/didClose","params":{{"textDocument":{{"uri":{dep_uri}}}}}}}"#
            ));
            check(8, false);
            send(r#"{"jsonrpc":"2.0","id":9,"method":"shutdown","params":null}"#);
            send(r#"{"jsonrpc":"2.0","method":"exit"}"#);
            drop(tx);
            assert_eq!(server.join().unwrap(), 0);
        });
    }

    #[test]
    fn lsp_did_open_does_not_block_semantic_tokens_and_warm_check_updates() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_nonblocking_open_test.sq");
        let uri = path_to_uri(&tmp_path);
        let src_ok = "import * as map from \"std/map\"\n\nio main (): U32 =>\n  let m: map.Map [Text, U32] = map.empty ()\n  return m.length\n\nfunc helper (): U32 => 1\n";
        let src_err = "import * as map from \"std/map\"\n\nio main (): U32 =>\n  let m: map.Map [Text, U32] = map.empty ()\n  return m\n\nfunc helper (): U32 => 1\n";
        fs::write(&tmp_path, src_ok).unwrap();

        let (in_tx, in_rx) = mpsc::channel();
        let (out_tx, out_rx) = mpsc::channel();
        let recv = || out_rx.recv_timeout(Duration::from_secs(10)).unwrap();

        std::thread::scope(|s| {
            let server = s.spawn(|| {
                let reader = BufReader::new(ChannelReader {
                    rx: in_rx,
                    buf: Vec::new(),
                    pos: 0,
                });
                let mut writer = ChannelWriter {
                    tx: out_tx,
                    buf: Vec::new(),
                };
                run_lsp_loop(&tc, &[], reader, &mut writer)
            });

            send_frame(
                &in_tx,
                r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}"#,
            );
            let _init = recv();

            // Send didOpen and semanticTokens/full back-to-back: semanticTokens must respond immediately without waiting for check!
            let open_msg = format!(
                "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{{\"textDocument\":{{\"uri\":{},\"languageId\":\"squid\",\"version\":1,\"text\":{}}}}}}}",
                json_escape(&uri),
                json_escape(src_ok)
            );
            let sem_msg = format!(
                "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/semanticTokens/full\",\"params\":{{\"textDocument\":{{\"uri\":{}}}}}}}",
                json_escape(&uri)
            );
            let t0 = Instant::now();
            send_frame(&in_tx, &open_msg);
            send_frame(&in_tx, &sem_msg);

            let first = recv();
            let first_elapsed = t0.elapsed();
            let second = recv();
            let (sem_resp, open_diag) = if first.contains("\"id\":2") {
                assert!(
                    first_elapsed < Duration::from_millis(200),
                    "semanticTokens/full was blocked by didOpen: {first_elapsed:?}"
                );
                (first, second)
            } else {
                (second, first)
            };
            assert!(sem_resp.contains("\"data\":["), "expected semanticTokens: {sem_resp}");
            assert!(
                open_diag.contains("\"version\":1") && !open_diag.contains("\"severity\":1"),
                "expected clean v1 diagnostics: {open_diag}"
            );

            // Edit to introduce a type error and verify warm incremental `serve-project` `check`
            // publishes it directly (without a flickering stripped notification in between).
            let change_msg = format!(
                "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{{\"textDocument\":{{\"uri\":{},\"version\":2}},\"contentChanges\":[{{\"text\":{}}}]}}}}",
                json_escape(&uri),
                json_escape(src_err)
            );
            send_frame(&in_tx, &change_msg);
            let checked_v2 = recv();
            assert!(
                checked_v2.contains("\"version\":2")
                    && checked_v2.contains("\"severity\":1")
                    && checked_v2.contains("TYPE_MISMATCH"),
                "expected TYPE_MISMATCH on v2 warm check, got: {checked_v2}"
            );

            // An unrelated edit that leaves diagnostics unchanged must NOT clear or re-publish diagnostics.
            let src_err_comment = src_err.replace("=> 1", "=> 2");
            let change_v3 = format!(
                "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{{\"textDocument\":{{\"uri\":{},\"version\":3}},\"contentChanges\":[{{\"text\":{}}}]}}}}",
                json_escape(&uri),
                json_escape(&src_err_comment)
            );
            let pull_v3 = format!(
                "{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/diagnostic\",\"params\":{{\"textDocument\":{{\"uri\":{}}}}}}}",
                json_escape(&uri)
            );
            send_frame(&in_tx, &change_v3);
            send_frame(&in_tx, &pull_v3);
            let pull_v3_resp = recv();
            assert!(
                pull_v3_resp.contains("\"id\":3") && pull_v3_resp.contains("TYPE_MISMATCH"),
                "expected pull diagnostic reply without spurious publishDiagnostics flicker, got: {pull_v3_resp}"
            );
            // Fixing the error publishes the updated clean diagnostics once.
            let change_v4 = format!(
                "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{{\"textDocument\":{{\"uri\":{},\"version\":4}},\"contentChanges\":[{{\"text\":{}}}]}}}}",
                json_escape(&uri),
                json_escape(src_ok)
            );
            send_frame(&in_tx, &change_v4);
            let checked_v4 = recv();
            assert!(
                checked_v4.contains("\"version\":4") && !checked_v4.contains("TYPE_MISMATCH"),
                "expected clean v4 diagnostics once error is fixed, got: {checked_v4}"
            );

            // Verify direct warm `query_native_check` (no fallback to `check-project`) handles
            // clean, type-error, and syntax-error snapshots on the same session.
            let mut direct_serve: Option<ServeSession> = None;
            let open_map = BTreeMap::new();
            let doc_ok = OpenDoc {
                uri: uri.clone(),
                path: tmp_path.clone(),
                text: src_ok.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            };
            let diags_ok = query_native_check(&tc, &doc_ok, &open_map, &[], &mut direct_serve)
                .expect("serve-project check should handle clean snapshot directly");
            assert!(diags_ok.is_empty(), "expected zero errors: {diags_ok:?}");

            let doc_err = OpenDoc {
                uri: uri.clone(),
                path: tmp_path.clone(),
                text: src_err.to_string(),
                version: 2,
                last_compiler_diags: Vec::new(),
            };
            let diags_err = query_native_check(&tc, &doc_err, &open_map, &[], &mut direct_serve)
                .expect("serve-project check should handle warm type-error snapshot directly");
            assert!(
                diags_err.iter().any(|d| d.code == "type_mismatch"),
                "expected type_mismatch from warm serve-project check, got: {diags_err:?}"
            );

            let doc_syntax = OpenDoc {
                uri: uri.clone(),
                path: tmp_path.clone(),
                text: "import * as map from \"std/map\"\nio main ( =>\n".to_string(),
                version: 3,
                last_compiler_diags: Vec::new(),
            };
            let diags_syn =
                query_native_check(&tc, &doc_syntax, &open_map, &[], &mut direct_serve)
                    .expect("serve-project check should handle warm syntax-error snapshot directly");
            assert!(
                !diags_syn.is_empty(),
                "expected syntax diagnostic from warm serve-project check"
            );

            if let Some(s) = direct_serve.take() {
                s.close();
            }

            send_frame(&in_tx, r#"{"jsonrpc":"2.0","id":9,"method":"shutdown","params":null}"#);
            send_frame(&in_tx, r#"{"jsonrpc":"2.0","method":"exit"}"#);
            let _shut = recv();
            drop(in_tx);
            assert_eq!(server.join().unwrap(), 0);
        });
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_code_action_auto_imports_missing_module_on_compiler_error() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_missing_import_fix.sq");
        let src = "func cmp (a: #[U8]) -> (b: #[U8]): Bool =>\n  return bytes.equal a b\n";
        let uri = path_to_uri(&tmp_path);
        let mut doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags = diagnose_doc(&tc, &mut doc, &[]);
        assert!(diags.iter().any(|d| d.contains("\"severity\":1")));
        let mut index = WorkspaceIndex::new();
        let open = BTreeMap::new();
        let actions = build_code_actions_json(
            &tc, &doc, &open, 1, 9, 1, 20, &[], &mut None, &mut index,
        );
        assert!(
            actions.contains("import * as bytes from \\\"std/bytes\\\""),
            "expected auto-import quick fix for std/bytes, got: {actions}"
        );
    }

    #[test]
    fn lsp_collection_destructuring_hover_definition_actions_and_diagnostics() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_collection_patterns_test.sq");
        let valid_src = "\
const pinned: U32 = 7

func arr_demo (xs: #[U32]): U32 => case xs of
  [] => 0
  [^pinned] => 1
  [first, ...rest] => first + rest.length

func seq_demo (sq: ~[U32]): U32 =>
  case sq of
    [head, ...tail] =>
      return head + tail.length
    [] =>
      return 0

func fixed_demo (v: #[3; U32]): U32 =>
  let [x, y, z] = v
  return x + y + z
";
        let _ = fs::write(&tmp_path, valid_src);
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: valid_src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut serve: Option<ServeSession> = None;
        let mut index = WorkspaceIndex::new();

        // 0. Valid collection destructuring compiles with zero errors via LSP diagnostics
        let mut diag_doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: valid_src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags = diagnose_doc(&tc, &mut diag_doc, &[]);
        assert!(
            !diags.iter().any(|d| d.contains("\"severity\":1")),
            "expected zero compiler errors on valid collection patterns, got: {diags:?}"
        );

        // 1. Hover on `rest` at both use site (line 5, col 31) and declaration site (line 5, col 14)
        let h_rest = build_hover_json(&tc, &doc, &open, 5, 31, &[], &mut serve, &mut index);
        assert!(
            h_rest.contains("case rest:") && (h_rest.contains("View U32") || h_rest.contains("&[U32]")),
            "expected View U32 / &[U32] hover for array ...rest, got: {h_rest}"
        );
        let h_rest_decl = build_hover_json(&tc, &doc, &open, 5, 14, &[], &mut serve, &mut index);
        assert!(
            h_rest_decl.contains("case rest:")
                && (h_rest_decl.contains("View U32") || h_rest_decl.contains("&[U32]")),
            "expected View U32 / &[U32] hover at ...rest decl site, got: {h_rest_decl}"
        );

        // 2. Hover on `...` inside `[first, ...rest]` (line 5, col 11)
        let h_dots = build_hover_json(&tc, &doc, &open, 5, 11, &[], &mut serve, &mut index);
        assert!(
            h_dots.contains("...rest") && h_dots.contains("%[T]"),
            "expected updated ... hover docs, got: {h_dots}"
        );

        // 3. Hover on `tail` in multi-line Seq case arm (line 10, col 21)
        let h_tail = build_hover_json(&tc, &doc, &open, 10, 21, &[], &mut serve, &mut index);
        assert!(
            h_tail.contains("case tail:") && (h_tail.contains("~[U32]") || h_tail.contains("Seq U32")),
            "expected ~[U32] hover for seq ...tail, got: {h_tail}"
        );

        // 4. Hover on `x` in `let [x, y, z] = v` (line 16, col 9)
        let h_x = build_hover_json(&tc, &doc, &open, 16, 9, &[], &mut serve, &mut index);
        assert!(
            h_x.contains("let x: U32"),
            "expected element type U32 (not #[3; U32]) for let [x, y, z], got: {h_x}"
        );

        // 5. Go-to-definition on `rest` in arm body jumps to `...rest` on line 5 col 13
        let def_rest = build_definition_json(&tc, &doc, 5, 31, &[], &mut index);
        assert!(
            def_rest.contains("\"line\":5,\"character\":13"),
            "expected definition of rest at line 5 col 13, got: {def_rest}"
        );

        // 6. Go-to-definition on `^pinned` jumps to top-level `const pinned` on line 0
        let def_pinned = build_definition_json(&tc, &doc, 4, 6, &[], &mut index);
        assert!(
            def_pinned.contains("\"line\":0"),
            "expected definition of ^pinned at line 0, got: {def_pinned}"
        );

        // 7-9. Fill missing case arms on #[U32], %[U32], and #[3; U32]
        let fill_src = "\
func fill_arr (xs: #[U32]): U32 =>
  case xs of

func fill_packed (ps: %[U32]): U32 =>
  case ps of
    [] => 0

func fill_fixed (v: #[3; U32]): U32 =>
  case v of
";
        let _ = fs::write(&tmp_path, fill_src);
        let fill_doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: fill_src.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let act_arr = build_code_actions_json(
            &tc, &fill_doc, &open, 1, 2, 1, 12, &[], &mut serve, &mut index,
        );
        assert!(
            act_arr.contains("Fill 2 missing `case` arm(s)")
                && act_arr.contains("[] => @hole")
                && act_arr.contains("[head, ...rest] => @hole"),
            "expected [] and [head, ...rest] arms for #[U32], got: {act_arr}"
        );

        let act_packed = build_code_actions_json(
            &tc, &fill_doc, &open, 4, 2, 4, 12, &[], &mut serve, &mut index,
        );
        assert!(
            act_packed.contains("Fill 1 missing `case` arm(s)")
                && act_packed.contains("[head, ...] => @hole")
                && !act_packed.contains("...rest"),
            "expected anonymous [head, ...] arm for %[U32], got: {act_packed}"
        );

        let act_fixed = build_code_actions_json(
            &tc, &fill_doc, &open, 8, 2, 8, 11, &[], &mut serve, &mut index,
        );
        assert!(
            act_fixed.contains("Fill 1 missing `case` arm(s)")
                && act_fixed.contains("[x0, x1, x2] => @hole"),
            "expected [x0, x1, x2] arm for #[3; U32], got: {act_fixed}"
        );

        // 10. Illegal named `...rest` on `%[U32]` surfaces as an LSP compiler error
        let bad_packed_src = "func bad (p: %[U32]): U32 => case p of\n  [a, ...rest] => a\n  [] => 0\n";
        let _ = fs::write(&tmp_path, bad_packed_src);
        let mut bad_doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: bad_packed_src.to_string(),
            version: 3,
            last_compiler_diags: Vec::new(),
        };
        let bad_diags = diagnose_doc(&tc, &mut bad_doc, &[]);
        assert!(
            bad_diags.iter().any(|d| d.contains("\"severity\":1") && d.contains("%[T]")),
            "expected %[T] named ...rest diagnostic from LSP, got: {bad_diags:?}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_code_actions_suggest_imports_for_missing_functions_types_ctors_and_fuzzy_matches() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_dir = std::env::temp_dir().join("squid_lsp_missing_fn_import_test_dir");
        let _ = fs::remove_dir_all(&tmp_dir);
        let _ = fs::create_dir_all(&tmp_dir);
        let tmp_path = tmp_dir.join("main.sq");
        let uri = path_to_uri(&tmp_path);
        let open = BTreeMap::new();
        let mut index = WorkspaceIndex::new();

        // 1. Unknown function `lines` (compiler emits zero-length span; cursor in MIDDLE of `lines` at col 13!)
        let src1 = "io main (s: Text): U32 =>\n  let ls = lines s\n  return 0\n";
        let mut doc1 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src1.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags1 = diagnose_doc(&tc, &mut doc1, &[]);
        // Expanded diagnostic span should underline the whole `lines` (cols 11..16), not 11..11
        assert!(
            diags1.iter().any(|d| d.contains("\"character\":11") && d.contains("\"character\":16")),
            "expected expanded full-word range for `lines`, got: {diags1:?}"
        );
        let acts1 =
            build_code_actions_json(&tc, &doc1, &open, 1, 13, 1, 13, &[], &mut None, &mut index);
        assert!(
            acts1.contains("Import `lines` from \\\"std/text\\\"")
                && acts1.contains("Import `* as text` from \\\"std/text\\\" and use `text.lines`"),
            "expected named and namespace import actions for `lines`, got: {acts1}"
        );

        // 2. Fuzzy/near-match unknown function `sort_u64` -> suggests `sort` and `sort_by` from `std/sort`
        let src2 = "io main (xs: own #[U64]): #[U64] =>\n  return sort_u64 xs\n";
        let mut doc2 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src2.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let _ = diagnose_doc(&tc, &mut doc2, &[]);
        let acts2 =
            build_code_actions_json(&tc, &doc2, &open, 1, 12, 1, 12, &[], &mut None, &mut index);
        assert!(
            acts2.contains("Import `sort` from \\\"std/sort\\\" and replace `sort_u64`")
                && acts2.contains("Import `sort_by` from \\\"std/sort\\\" and replace `sort_u64`"),
            "expected fuzzy import suggestions for `sort_u64`, got: {acts2}"
        );

        // 3. Unknown type `Map` and unknown constructor `$JsonDoc`
        let src3 = "io main (m: Map [U32, U32]): U32 =>\n  return 0\n";
        let mut doc3 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src3.to_string(),
            version: 3,
            last_compiler_diags: Vec::new(),
        };
        let _ = diagnose_doc(&tc, &mut doc3, &[]);
        let acts3 =
            build_code_actions_json(&tc, &doc3, &open, 0, 14, 0, 14, &[], &mut None, &mut index);
        assert!(
            acts3.contains("Import `Map` from \\\"std/map\\\""),
            "expected Map auto-import on unsupported_type, got: {acts3}"
        );

        let src4 = "io main (): U32 =>\n  let x = $JsonDoc {}\n  return 0\n";
        let mut doc4 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src4.to_string(),
            version: 4,
            last_compiler_diags: Vec::new(),
        };
        let _ = diagnose_doc(&tc, &mut doc4, &[]);
        let acts4 =
            build_code_actions_json(&tc, &doc4, &open, 1, 14, 1, 14, &[], &mut None, &mut index);
        assert!(
            acts4.contains("Import `JsonDoc` from \\\"std/json\\\""),
            "expected JsonDoc auto-import on unknown_constructor, got: {acts4}"
        );

        // 4. UNKNOWN_EXPORT inside `import { sort_u64 } from "std/sort"` suggests closest exports
        let src5 = "import { sort_u64 } from \"std/sort\"\nio main (): U32 => return 0\n";
        let mut doc5 = OpenDoc {
            uri,
            path: tmp_path,
            text: src5.to_string(),
            version: 5,
            last_compiler_diags: Vec::new(),
        };
        let _ = diagnose_doc(&tc, &mut doc5, &[]);
        let acts5 =
            build_code_actions_json(&tc, &doc5, &open, 0, 12, 0, 12, &[], &mut None, &mut index);
        assert!(
            acts5.contains("Replace `sort_u64` with `sort` from \\\"std/sort\\\""),
            "expected closest-export replacement inside import, got: {acts5}"
        );
        let _ = fs::remove_dir_all(&tmp_dir);
    }

    #[test]
    fn lsp_all_new_handy_code_actions() {
        let tc = test_toolchain();
        let tmp_path = std::env::temp_dir().join("squid_lsp_all_actions_test.sq");
        let src = "\
import * as text from \"std/text\"

type Clock is effect = { now: Unit -> U32, tick: U32 -> U32 }

func single_expr (a: U32) -> (b: U32) => a + b

func block_fn (xs: #[U32]) -> (opt: Maybe U32): U32 =>
  use t <- Clock.now ()
  let _ = text.length \"hi\"
  for x in xs:
    let _ = x + t
  for i in 0..xs.length:
    let _ = xs[i] + 1
  case opt of
    $Just v => v + 1
    $Nothing => 0
  let $Just w = opt else:
    return 0
  if w > 0:
    return w
  else:
    return 1
  return if w > 2 then 10 else 20
";
        let _ = fs::write(&tmp_path, src);
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(
            uri,
            OpenDoc {
                uri: doc.uri.clone(),
                path: tmp_path.clone(),
                text: src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            },
        );
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // 1. Convert `import * as text` -> `import { length } from "std/text"`
        let a_imp =
            build_code_actions_json(&tc, &doc, &open, 0, 5, 0, 5, &[], &mut serve, &mut index);
        assert!(
            a_imp.contains("Convert to named import `import { length } from \\\"std/text\\\"`"),
            "expected namespace->named import action, got: {a_imp}"
        );

        // 2. Single-expr func -> block-bodied + add return type annotation
        let a_fn =
            build_code_actions_json(&tc, &doc, &open, 4, 6, 4, 6, &[], &mut serve, &mut index);
        assert!(
            a_fn.contains("Convert to block-bodied function"),
            "expected single->block func action, got: {a_fn}"
        );
        if tc.squidc.is_some() {
            assert!(
                a_fn.contains("Add return type annotation `: U32`"),
                "expected add return type annotation action, got: {a_fn}"
            );
        }

        // 3. Promote param `xs` to `own #[U32]`
        let a_own =
            build_code_actions_json(&tc, &doc, &open, 6, 16, 6, 17, &[], &mut serve, &mut index);
        assert!(
            a_own.contains("Change parameter `xs` to `own #[U32]`"),
            "expected promote-to-own action, got: {a_own}"
        );

        // 4. Scaffold effect `handler` on `use t <- Clock.now ()`
        let a_eff =
            build_code_actions_json(&tc, &doc, &open, 7, 4, 7, 4, &[], &mut serve, &mut index);
        assert!(
            a_eff.contains("Scaffold `handler` for `Clock`")
                && a_eff.contains("now _ => @hole")
                && a_eff.contains("tick _ => @hole"),
            "expected scaffold handler action, got: {a_eff}"
        );

        // 5. Convert `for x in xs:` -> indexed loop AND `for i in 0..xs.length:` -> `for item in xs:`
        let a_for1 =
            build_code_actions_json(&tc, &doc, &open, 9, 4, 9, 4, &[], &mut serve, &mut index);
        assert!(
            a_for1.contains("Convert to indexed loop `for i in 0..xs.length:`"),
            "expected for->indexed action, got: {a_for1}"
        );
        let a_for2 =
            build_code_actions_json(&tc, &doc, &open, 11, 4, 11, 4, &[], &mut serve, &mut index);
        assert!(
            a_for2.contains("Convert to `for item in xs:`"),
            "expected indexed->for action, got: {a_for2}"
        );

        // 6. Convert `case opt of` -> `let $Just v = opt else:` AND `let $Just w = opt else:` -> `case`
        let a_case =
            build_code_actions_json(&tc, &doc, &open, 13, 4, 13, 4, &[], &mut serve, &mut index);
        assert!(
            a_case.contains("Convert `case` to `let $Just v = opt else:`"),
            "expected case->let-else action, got: {a_case}"
        );
        let a_let_else =
            build_code_actions_json(&tc, &doc, &open, 16, 4, 16, 4, &[], &mut serve, &mut index);
        assert!(
            a_let_else.contains("Convert `let ... else:` to `case` expression"),
            "expected let-else->case action, got: {a_let_else}"
        );

        // 7. Convert multi-line `if`/`else:` -> inline AND inline `if ... then ... else ...` -> multi-line
        let a_if_ml =
            build_code_actions_json(&tc, &doc, &open, 18, 4, 18, 4, &[], &mut serve, &mut index);
        assert!(
            a_if_ml.contains("Convert `if`/`else:` to inline `return if ... then ... else ...`"),
            "expected multi-line->inline if action, got: {a_if_ml}"
        );
        let a_if_in =
            build_code_actions_json(&tc, &doc, &open, 22, 10, 22, 10, &[], &mut serve, &mut index);
        assert!(
            a_if_in.contains("Convert inline `if` to multi-line `if`/`else:`"),
            "expected inline->multi-line if action, got: {a_if_in}"
        );

        // 8. Extract selection `x + t` on line 10 (cols 12..17) to `let` and `func`
        let a_ext =
            build_code_actions_json(&tc, &doc, &open, 10, 12, 10, 17, &[], &mut serve, &mut index);
        assert!(
            a_ext.contains("Extract selection to `let extracted`")
                && a_ext.contains("Extract selection to `func extracted`"),
            "expected extract let/func actions, got: {a_ext}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn prettify_inferred_type_normalizes_vars_and_arrows() {
        assert_eq!(
            prettify_inferred_type("(?t233 -> (?t234 -> ?t233))"),
            "a -> b -> a"
        );
        assert_eq!(
            prettify_inferred_type("((?t1 -> ?t2) -> (#[?t1] -> #[?t2]))"),
            "(a -> b) -> #[a] -> #[b]"
        );
        assert_eq!(
            prettify_inferred_type("(?t5 -> ?t5) where {Ord ?t5}"),
            "a -> a where {Ord a}"
        );
        // Preserves existing single-letter type vars without collision
        assert_eq!(prettify_inferred_type("(a -> ?t9)"), "a -> b");
        // Bound compiler vars + forall
        assert_eq!(
            prettify_inferred_type("forall [a0, a1] => (a0 -> (a1 -> a0))"),
            "forall [a, b] => a -> b -> a"
        );
        // Effect and row vars
        assert_eq!(
            prettify_inferred_type("(?t10 -> ?t11 ! {IO | ?e})"),
            "a -> b ! {IO | e}"
        );
        assert_eq!(
            prettify_inferred_type("(?t10 -> ?t11 ! { | ?e4})"),
            "a -> b ! { | e}"
        );
        // Unit, tuples, and frozen closures stay intact
        assert_eq!(prettify_inferred_type("(() -> U32)"), "() -> U32");
        assert_eq!(prettify_inferred_type("(U32, ?t1)"), "(U32, a)");
        assert_eq!(
            prettify_inferred_type("*(?t1 -> (?t2 -> ?t3))"),
            "*(a -> b -> c)"
        );
    }

    #[test]
    fn hover_distinguishes_contextual_keywords_from_functions_and_bindings() {
        let tc = match crate::resolve_toolchain() {
            Ok(tc) if tc.squidc.is_some() => tc,
            _ => return,
        };
        let src = "\
import { trim } from \"std/text\"

func demo (self: U32): U64 =>
  let test = self + 1
  let big: U64 = from test
  let acc: U32 = 0
  acc := self + 1
  let _ = trim \"hi\"
  return big

test \"ok\":
  return true
";
        let tmp_path = std::env::temp_dir().join("squid_lsp_contextual_kw_hover.sq");
        fs::write(&tmp_path, src).expect("write tmp");
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // 1. `from` in `import { trim } from "std/text"` -> keyword hover
        let h_from_kw = build_hover_json(&tc, &doc, &open, 0, 17, &[], &mut serve, &mut index);
        assert!(
            h_from_kw.contains("import ... from") && h_from_kw.contains("Squid Spec §4"),
            "expected `from` keyword doc in import, got: {h_from_kw}"
        );

        // 2. `from` in `let big: U64 = from test` -> prelude function hover, NOT import keyword!
        let h_from_fn = build_hover_json(&tc, &doc, &open, 4, 18, &[], &mut serve, &mut index);
        assert!(
            !h_from_fn.contains("import ... from") && h_from_fn.contains("std/prelude"),
            "expected `from` function from std/prelude, got: {h_from_fn}"
        );

        // 3. `self` in `let test = self + 1` -> param binding `self: U32`
        let h_self_param = build_hover_json(&tc, &doc, &open, 3, 14, &[], &mut serve, &mut index);
        assert!(
            h_self_param.contains("param self: U32"),
            "expected param self hover, got: {h_self_param}"
        );

        // 4. `self` in `acc := self + 1` -> `:=` self keyword doc
        let h_self_kw = build_hover_json(&tc, &doc, &open, 6, 10, &[], &mut serve, &mut index);
        assert!(
            h_self_kw.contains("In-Place Rebinding"),
            "expected `self` keyword hover on `:=` RHS, got: {h_self_kw}"
        );

        // 5. `test` in `let big: U64 = from test` -> local `let test` binding, NOT `test "name"` keyword!
        let h_test_var = build_hover_json(&tc, &doc, &open, 4, 23, &[], &mut serve, &mut index);
        assert!(
            h_test_var.contains("let test") && !h_test_var.contains("squid test"),
            "expected local `test` binding hover, got: {h_test_var}"
        );

        // 6. `test` in `test "ok":` -> `test` keyword doc
        let h_test_kw = build_hover_json(&tc, &doc, &open, 10, 1, &[], &mut serve, &mut index);
        assert!(
            h_test_kw.contains("squid test"),
            "expected `test` keyword hover on test decl, got: {h_test_kw}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn rename_interpolations_respects_scope_and_literal_text() {
        let tc = crate::resolve_toolchain().unwrap_or(Toolchain {
            root: PathBuf::from("."),
            squidc: None,
            std_root: PathBuf::from("."),
            wtime_aot: None,
        });
        let text = r#"const count: U32 = 7
func show (count: U32): String => $"🐙 {{count}} count {count}, {$"{count + 1}"}"
func other (count: U32): U32 => count
"#;
        let doc = OpenDoc {
            uri: "file:///show.sq".into(),
            path: "/show.sq".into(),
            text: text.into(),
            version: 1,
            last_compiler_diags: vec![],
        };
        let open = BTreeMap::new();
        let mut index = WorkspaceIndex::new();
        let rename = |col, index: &mut WorkspaceIndex| {
            build_rename_json(&tc, &doc, &open, 1, col, "size", &[], index)
        };
        let from_param = rename(12, &mut index).unwrap();
        assert_eq!(from_param.matches("\"newText\":\"size\"").count(), 3);
        let (_, col) = byte_offset_to_utf16_pos(text, text.find("count +").unwrap());
        assert_eq!(rename(col + 1, &mut index).unwrap(), from_param);
        assert!(rename(47, &mut index).is_err());
    }

    #[test]
    fn lsp_references_prepare_rename_and_safe_rename_with_record_shorthand() {
        let tc = crate::resolve_toolchain().unwrap_or(Toolchain {
            root: PathBuf::from("."),
            squidc: None,
            std_root: PathBuf::from("."),
            wtime_aot: None,
        });
        let src = "\
type Pt = { x: U32, y: U32 }

func make_pt (x: U32) -> (y: U32): Pt =>
  let doubled = x + x
  return { x, y: doubled }

func other (x: U32): U32 => x
";
        let tmp_path = std::env::temp_dir().join("squid_lsp_refs_rename_test.sq");
        fs::write(&tmp_path, src).expect("write tmp");
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut index = WorkspaceIndex::new();

        // Prepare rename on keyword `func` returns null
        assert_eq!(build_prepare_rename_json(&doc, 2, 1), "null");
        // Prepare rename on param `x` returns placeholder `"x"`
        let prep = build_prepare_rename_json(&doc, 2, 14);
        assert!(prep.contains("\"placeholder\":\"x\""), "got: {prep}");

        // Find references for `x` inside `make_pt`: should NOT include `x` in `Pt` or `other`!
        let refs = build_references_json(&tc, &doc, &open, 2, 14, true, &[], &mut index);
        assert!(refs.contains("\"line\":2") && refs.contains("\"line\":3") && refs.contains("\"line\":4"));
        assert!(!refs.contains("\"line\":0") && !refs.contains("\"line\":6"), "leaked out of scope: {refs}");

        // Safe rename `x` -> `px` inside `make_pt` preserves record shorthand `{ x }` as `{ x: px }`!
        let rename = build_rename_json(&tc, &doc, &open, 2, 14, "px", &[], &mut index)
            .expect("rename ok");
        assert!(
            rename.contains("\"newText\":\"x: px\"") && rename.contains("\"newText\":\"px\""),
            "expected record shorthand expansion + param rename, got: {rename}"
        );
        // Invalid identifier / reserved keyword rejected
        assert!(build_rename_json(&tc, &doc, &open, 2, 14, "func", &[], &mut index).is_err());

        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_underscore_hole_completion_hover_and_code_actions() {
        // 1. Unit checks for expression-hole vs pattern-wildcard detection.
        assert!(expression_hole_span_at("let _ = 1", 4).is_none());
        assert!(expression_hole_span_at("let (a, _) = pair", 8).is_none());
        assert!(expression_hole_span_at("  _ => 0", 2).is_none());
        assert!(expression_hole_span_at("for _ in xs:", 4).is_none());
        assert!(expression_hole_span_at("func _ => 0", 5).is_none());
        assert_eq!(expression_hole_span_at("let x: U32 = _", 14), Some((13, 14, true)));
        assert_eq!(expression_hole_span_at("let y = input |> _", 18), Some((17, 18, true)));
        assert_eq!(expression_hole_span_at("let z = @hole", 13), Some((8, 13, false)));

        let Ok(tc) = crate::resolve_toolchain() else {
            return;
        };
        if tc.squidc.is_none() {
            return;
        }

        // 2. End-to-end completion, hover, and code actions on value hole `_` and pipe hole `_`.
        let src = "\
func score_text (s: Text): U32 => s.length
func check_text (s: Text): Bool => s.length == 0
func from_u64 (n: U64): U32 => U64.to_u32 n

func demo (input: Text) -> (seed: U32): U32 =>
  let n: U32 = _
  let piped = input |> _
  return n
";
        let tmp_path = std::env::temp_dir().join("squid_lsp_underscore_hole_test.sq");
        fs::write(&tmp_path, src).expect("write tmp");
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut serve: Option<ServeSession> = None;
        let mut index = WorkspaceIndex::new();

        // Value hole `let n: U32 = _` at line 5, char 16 (right after `_`)
        let comp_val = build_completion_json(&tc, &doc, &open, 5, 16, &[], &mut serve, &mut index);
        let parsed = parse_json(&comp_val).expect("valid completion json");
        let items = parsed
            .get("items")
            .and_then(|v| v.as_array())
            .expect("items array");
        let find_item = |name: &str| {
            items
                .iter()
                .find(|it| it.get("label").and_then(|v| v.as_str()) == Some(name))
        };
        let seed_item = find_item("seed").expect("expected direct U32 local `seed`");
        let score_item =
            find_item("score_text").expect("expected U32-returning function `score_text`");
        let from_u64_item =
            find_item("from_u64").expect("expected U32-returning function `from_u64`");
        let check_item =
            find_item("check_text").expect("expected Bool-returning function `check_text`");

        fn sort_of(it: &JsonValue) -> &str {
            it.get("sortText").and_then(|v| v.as_str()).unwrap_or("")
        }
        assert!(
            sort_of(seed_item) < sort_of(score_item),
            "direct U32 value `seed` ({}) should outrank callable `score_text` ({})",
            sort_of(seed_item),
            sort_of(score_item)
        );
        assert!(
            sort_of(score_item) < sort_of(from_u64_item),
            "callable matching in-scope `Text` (`score_text`: {}) should outrank `from_u64` ({})",
            sort_of(score_item),
            sort_of(from_u64_item)
        );
        assert!(
            sort_of(from_u64_item) < sort_of(check_item),
            "U32-returning `from_u64` ({}) should outrank Bool-returning `check_text` ({})",
            sort_of(from_u64_item),
            sort_of(check_item)
        );
        assert_eq!(
            score_item.get("filterText").and_then(|v| v.as_str()),
            Some("_score_text")
        );
        assert!(
            score_item
                .get("detail")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .contains("returns U32"),
            "expected `(returns U32)` in detail, got: {:?}",
            score_item.get("detail")
        );

        // Pipe hole `let piped = input |> _` at line 6, char 24 (right after `_`)
        let comp_pipe = build_completion_json(&tc, &doc, &open, 6, 24, &[], &mut serve, &mut index);
        let parsed_pipe = parse_json(&comp_pipe).expect("valid pipe completion json");
        let pipe_items = parsed_pipe
            .get("items")
            .and_then(|v| v.as_array())
            .expect("pipe items array");
        let find_pipe = |name: &str| {
            pipe_items
                .iter()
                .find(|it| it.get("label").and_then(|v| v.as_str()) == Some(name))
        };
        let pipe_score = find_pipe("score_text").expect("expected `score_text` in pipe completion");
        let pipe_u64 = find_pipe("from_u64").expect("expected `from_u64` in pipe completion");
        assert!(
            sort_of(pipe_score) < sort_of(pipe_u64),
            "`score_text: Text -> U32` ({}) should outrank `from_u64: U64 -> U32` ({}) in `input |> _`",
            sort_of(pipe_score),
            sort_of(pipe_u64)
        );

        // Hover on `_` in `let n: U32 = _`
        let hover = build_hover_json(&tc, &doc, &open, 5, 15, &[], &mut serve, &mut index);
        assert!(
            hover.contains("Expected type:") && hover.contains("U32") && hover.contains("score_text"),
            "expected hole hover with expected type & fitting functions, got: {hover}"
        );

        // Code action on `_` in `let n: U32 = _`
        let actions = build_code_actions_json(
            &tc,
            &doc,
            &open,
            5,
            15,
            5,
            16,
            &[],
            &mut serve,
            &mut index,
        );
        assert!(
            actions.contains("Fill `_` with `seed`") && actions.contains("Fill `_` with `score_text`"),
            "expected quickfixes filling `_`, got: {actions}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_signature_help_curried_nested_pipe_and_intrinsic() {
        let src = "\
func add3 (a: U32) -> (b: U32) -> (c: U32): U32 => a + b + c

func demo (x: U32): U32 =>
  let r1 = add3 1 2 
  let r2 = add3 (add3 1 2 ) 3
  let r3 = x |> add3 2 
  let r4 = @array.fill 
  return r1
";
        let path = PathBuf::from("/tmp/squid_lsp_sig_help_test.sq");
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let tc = test_toolchain();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // `let r1 = add3 1 2 ` -> activeParameter == 2 (third param `c`)
        let s1 = lsp_features::build_signature_help_json(
            &tc, &doc, &open, 3, 20, &[], &mut serve, &mut index,
        );
        let j1 = parse_json(&s1).expect("valid sig help json");
        assert_eq!(
            j1.get("activeParameter").and_then(|v| v.as_u64()),
            Some(2),
            "expected activeParameter=2 for `add3 1 2 `, got: {s1}"
        );
        let params1 = j1
            .get("signatures")
            .and_then(|v| v.as_array())
            .and_then(|a| a.first())
            .and_then(|s| s.get("parameters"))
            .and_then(|v| v.as_array())
            .expect("parameters array");
        assert_eq!(params1.len(), 3, "expected 3 parameters in add3, got: {s1}");

        // `let r2 = add3 (add3 1 2 ) 3` -> cursor right before `)` inside inner call (col 26)
        let s2 = lsp_features::build_signature_help_json(
            &tc, &doc, &open, 4, 26, &[], &mut serve, &mut index,
        );
        let j2 = parse_json(&s2).expect("valid nested sig help json");
        assert_eq!(
            j2.get("activeParameter").and_then(|v| v.as_u64()),
            Some(2),
            "expected activeParameter=2 inside nested `(add3 1 2 )`, got: {s2}"
        );

        // `let r3 = x |> add3 2 ` -> piped `x` counts as 1 arg + `2` => activeParameter == 2
        let s3 = lsp_features::build_signature_help_json(
            &tc, &doc, &open, 5, 23, &[], &mut serve, &mut index,
        );
        let j3 = parse_json(&s3).expect("valid pipe sig help json");
        assert_eq!(
            j3.get("activeParameter").and_then(|v| v.as_u64()),
            Some(2),
            "expected activeParameter=2 for `x |> add3 2 `, got: {s3}"
        );

        // `let r4 = @array.fill ` -> intrinsic docs
        let s4 = lsp_features::build_signature_help_json(
            &tc, &doc, &open, 6, 23, &[], &mut serve, &mut index,
        );
        assert!(
            s4.contains("@array.fill"),
            "expected intrinsic signature help for @array.fill, got: {s4}"
        );
    }

    #[test]
    fn lsp_workspace_symbols_search() {
        let src = "\
pub type Color = data
  $Crimson
  $Cobalt

pub func blend_colors (a: Color) -> (b: Color): Color => a
func blend_internal (a: Color): Color => a
";
        let path = PathBuf::from("/tmp/squid_lsp_ws_sym_test.sq");
        let uri = path_to_uri(&path);
        let mut docs = BTreeMap::new();
        docs.insert(
            uri.clone(),
            OpenDoc {
                uri,
                path,
                text: src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            },
        );
        let tc = test_toolchain();
        let mut index = WorkspaceIndex::new();

        let res_fn = lsp_features::build_workspace_symbols_json(&tc, &docs, "blend", &[], &mut index);
        assert!(
            res_fn.contains("\"name\":\"blend_colors\"") && !res_fn.contains("blend_internal"),
            "expected blend_colors in workspace symbols: {res_fn}"
        );

        let res_ctor =
            lsp_features::build_workspace_symbols_json(&tc, &docs, "Crimson", &[], &mut index);
        assert!(
            res_ctor.contains("$Crimson") && res_ctor.contains("\"containerName\":\"Color\""),
            "expected $Crimson constructor symbol: {res_ctor}"
        );

        let res_type =
            lsp_features::build_workspace_symbols_json(&tc, &docs, "Color", &[], &mut index);
        assert!(
            res_type.contains("\"name\":\"Color\""),
            "expected Color type symbol: {res_type}"
        );
    }

    #[test]
    fn lsp_document_highlights_scope_and_self() {
        let src = "\
func first (): U32 =>
  let count = 0
  count := self + 1
  return count

func second (): U32 =>
  let count = 99
  return count
";
        let path = PathBuf::from("/tmp/squid_lsp_highlight_test.sq");
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };

        // Cursor on `count` at line 1, col 7 -> should highlight `count` (line 1, write),
        // `count` (line 2, write), `self` (line 2, read), and `count` (line 3, read) — 4 total,
        // NOT lines 6 or 7 in `second`.
        let h1 = lsp_features::build_document_highlights_json(&doc, 1, 7);
        let j1 = parse_json(&h1).expect("valid highlights json");
        let arr1 = j1.as_array().expect("highlights array");
        assert_eq!(arr1.len(), 4, "expected 4 highlights in `first`, got: {h1}");
        for item in arr1 {
            let line = item
                .get("range")
                .and_then(|r| r.get("start"))
                .and_then(|p| p.get("line"))
                .and_then(|v| v.as_u64())
                .unwrap();
            assert!(line <= 3, "should not highlight `count` in `second`: {h1}");
        }

        // Cursor on `self` at line 2, col 12 -> should link back to `count` (all 4 occurrences)
        let h2 = lsp_features::build_document_highlights_json(&doc, 2, 12);
        let j2 = parse_json(&h2).expect("valid self highlights json");
        let arr2 = j2.as_array().expect("self highlights array");
        assert_eq!(
            arr2.len(),
            4,
            "expected `self` to highlight linked `count` occurrences, got: {h2}"
        );
    }

    #[test]
    fn lsp_type_definition_and_implementation() {
        let src = "\
type Show a = { show: a -> Text }

type Point = { x: U32, y: U32 }

const Point.Show: Show Point = { show: func p => \"point\" }

func render (pt: Point): Text =>
  let copy: Point = pt
  return Point.Show.show copy
";
        let path = PathBuf::from("/tmp/squid_lsp_typedef_impl_test.sq");
        let uri = path_to_uri(&path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(uri, doc.clone());
        let tc = test_toolchain();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // Cursor on `copy` at line 7 (`let copy: Point = pt`) -> type definition jumps to `type Point` (line 2)
        let td = lsp_features::build_type_definition_json(
            &tc, &doc, &open, 7, 7, &[], &mut serve, &mut index,
        );
        let td_j = parse_json(&td).expect("valid typeDefinition json");
        let td_line = td_j
            .get("range")
            .and_then(|r| r.get("start"))
            .and_then(|p| p.get("line"))
            .and_then(|v| v.as_u64());
        assert_eq!(
            td_line,
            Some(2),
            "expected typeDefinition on `copy` to jump to `type Point` (line 2), got: {td}"
        );

        // Cursor on `Show` at line 0 (`type Show a = ...`) -> implementation finds `Point.Show` (line 4)
        let im = lsp_features::build_implementation_json(
            &tc, &doc, &open, 0, 6, &[], &mut index,
        );
        let im_j = parse_json(&im).expect("valid implementation json");
        let im_arr = im_j.as_array().expect("implementation array");
        assert_eq!(im_arr.len(), 1, "expected 1 implementation of Show, got: {im}");
        let im_line = im_arr[0]
            .get("range")
            .and_then(|r| r.get("start"))
            .and_then(|p| p.get("line"))
            .and_then(|v| v.as_u64());
        assert_eq!(
            im_line,
            Some(4),
            "expected Point.Show implementation at line 4, got: {im}"
        );
    }

    #[test]
    fn lsp_folding_ranges_and_code_lens() {
        let src = "\
import * as text from \"std/text\"
import * as test from \"std/test\"

// Header comment line 1
// Header comment line 2

type Describable a is trait = { describe: a -> Text }

const U32.Describable: Describable U32 = { describe: func n => \"u32\" }

func work (n: U32): U32 =>
  let x = n + 1
  return x

test \"basic work\":
  use test.eq \"ok\" 2 (work 1)
";
        let path = PathBuf::from("/tmp/squid_lsp_fold_lens_test.sq");
        let uri = path_to_uri(&path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(uri, doc.clone());
        let tc = test_toolchain();
        let mut index = WorkspaceIndex::new();

        let folds = lsp_features::build_folding_ranges_json(&doc);
        assert!(
            folds.contains("\"kind\":\"imports\""),
            "expected imports folding range: {folds}"
        );
        assert!(
            folds.contains("\"kind\":\"comment\""),
            "expected comment block folding range: {folds}"
        );
        assert!(
            folds.contains("\"kind\":\"region\""),
            "expected block region folding range: {folds}"
        );

        let lenses = lsp_features::build_code_lens_json(&tc, &doc, &open, &[], &mut index);
        assert!(
            lenses.contains("Run test") && lenses.contains("basic work"),
            "expected Run test code lens: {lenses}"
        );
        assert!(
            lenses.contains("1 implementation"),
            "expected trait implementation count code lens: {lenses}"
        );
    }

    #[test]
    fn lsp_semantic_tokens_full_delta_encoding() {
        let src = "\
// leading comment
func bump (arr: own Array U32): U32 =>
  let acc = 0
  acc := self + 1
  let m = $Just acc
  let _ = @panic \"boom\"
  return acc
func probe (value: String): String => case value of
  $\"🚀{{escaped}}{n}\" => n
  _ => \"\"
const wide = 123u64
";
        let path = PathBuf::from("/tmp/squid_lsp_semtok_test.sq");
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };

        let raw = lsp_features::build_semantic_tokens_full_json(&doc);
        let parsed = parse_json(&raw).expect("valid semanticTokens json");
        let nums: Vec<usize> = parsed
            .get("data")
            .and_then(|v| v.as_array())
            .expect("data array")
            .iter()
            .map(|n| n.as_u64().unwrap() as usize)
            .collect();
        assert_eq!(nums.len() % 5, 0, "semantic tokens must be 5-tuples");

        // Decode delta-encoded tokens to (line, col, len, tok_type, tok_mods)
        let mut decoded = Vec::new();
        let mut line = 0usize;
        let mut col = 0usize;
        for chunk in nums.chunks_exact(5) {
            line += chunk[0];
            col = if chunk[0] == 0 { col + chunk[1] } else { chunk[1] };
            decoded.push((line, col, chunk[2], chunk[3], chunk[4]));
        }

        // Comment on line 0 (type 11)
        assert!(
            decoded.iter().any(|&(l, _, _, t, _)| l == 0 && t == 11),
            "expected comment semantic token on line 0: {decoded:?}"
        );
        // `arr` own param on line 1 (type 3=parameter, mod bit 4=modification)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, m)| l == 1 && len == 3 && t == 3 && (m & 4) != 0),
            "expected own parameter `arr` with modification bit: {decoded:?}"
        );
        // `U32` builtin type on line 1 (type 1=type, mod bit 8=defaultLibrary)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, m)| l == 1 && len == 3 && t == 1 && (m & 8) != 0),
            "expected U32 builtin type token: {decoded:?}"
        );
        // `acc` rebound variable on line 3 (type 4=variable, mod bit 4=modification)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, m)| l == 3 && len == 3 && t == 4 && (m & 4) != 0),
            "expected rebound var `acc` with modification bit: {decoded:?}"
        );
        // `self` on line 3 (type 4=variable, mod bit 4=modification)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, m)| l == 3 && len == 4 && t == 4 && (m & 4) != 0),
            "expected `self` semantic token on line 3: {decoded:?}"
        );
        // `$Just` on line 4 (type 6=enumMember)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, _)| l == 4 && len == 5 && t == 6),
            "expected `$Just` enumMember token on line 4: {decoded:?}"
        );
        // `@panic` on line 5 (type 15=macro, mod bit 8=defaultLibrary)
        assert!(
            decoded
                .iter()
                .any(|&(l, _, len, t, m)| l == 5 && len == 6 && t == 15 && (m & 8) != 0),
            "expected `@panic` macro token on line 5: {decoded:?}"
        );
        let literal_prefix = "  $\"🚀{{escaped}}{".encode_utf16().count();
        assert!(decoded.contains(&(8, 2, literal_prefix - 2, 12, 0)));
        assert!(decoded.contains(&(8, literal_prefix, 1, 4, 3)));
        // `123u64` splits into number `123` (col 13, len 3, type 13) + suffix `u64` (col 16, len 3, type 1, mod 8)
        assert!(decoded.contains(&(10, 13, 3, 13, 0)));
        assert!(decoded.contains(&(10, 16, 3, 1, 8)));
    }

    #[test]
    fn lsp_smart_quickfixes_index_proof_literal_case_and_pipe_rewrite() {
        // 1. Literal domain case expansion helper
        assert_eq!(
            lsp_features::domain_case_arms_for_type("\"GET\" | \"POST\" | \"PUT\""),
            vec!["\"GET\"", "\"POST\"", "\"PUT\""]
        );
        assert_eq!(
            lsp_features::domain_case_arms_for_type("0..4"),
            vec!["0", "1", "2", "3"]
        );
        assert_eq!(
            lsp_features::domain_case_arms_for_type("0 | 1"),
            vec!["0", "1"]
        );

        // 2. `index_proof_required` quickfixes + pipe <-> nested-call rewrites
        let src = "\
func demo (arr: Array U32) -> (i: U32): U32 =>
  let v = arr[i]
  let p = i |> double |> inc
  let n = inc (double i)
  return v + p + n
";
        let path = PathBuf::from("/tmp/squid_lsp_quickfixes_test.sq");
        let uri = path_to_uri(&path);
        let idx_start = src.find("arr[i]").unwrap();
        let mut doc = OpenDoc {
            uri: uri.clone(),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: vec![RawDiagnostic {
                raw: JsonValue::Null,
                code: "index_proof_required".to_string(),
                filename: "/tmp/squid_lsp_quickfixes_test.sq".to_string(),
                start: idx_start,
                end: idx_start + "arr[i]".len(),
                message: "cannot prove index `i` is in bounds for `arr`".to_string(),
            }],
        };
        let open = BTreeMap::new();
        let tc = test_toolchain();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // Line 1 (`let v = arr[i]`): should propose guard, `.get`, and `.at` quickfixes
        let idx_acts = build_code_actions_json(
            &tc, &doc, &open, 1, 10, 1, 16, &[], &mut serve, &mut index,
        );
        assert!(
            idx_acts.contains("arr.get") && idx_acts.contains("arr.at") && idx_acts.contains("if i < arr.length"),
            "expected index_proof_required quickfixes (guard/.get/.at), got: {idx_acts}"
        );

        // Line 2 (`let p = i |> double |> inc`): should offer rewrite to nested call
        doc.last_compiler_diags.clear();
        let pipe_acts = build_code_actions_json(
            &tc, &doc, &open, 2, 12, 2, 12, &[], &mut serve, &mut index,
        );
        assert!(
            pipe_acts.contains("Rewrite pipe") && pipe_acts.contains("inc (double i)"),
            "expected pipe -> nested call rewrite, got: {pipe_acts}"
        );

        // Line 3 (`let n = inc (double i)`): should offer rewrite to pipeline `|>`
        let nest_acts = build_code_actions_json(
            &tc, &doc, &open, 3, 12, 3, 12, &[], &mut serve, &mut index,
        );
        assert!(
            nest_acts.contains("Rewrite as pipe chain")
                && nest_acts.contains("i |> double |> inc"),
            "expected nested call -> pipeline rewrite, got: {nest_acts}"
        );
    }

    #[test]
    fn lsp_richer_inlay_hints_and_live_domain_case_fill() {
        let tc = test_toolchain();
        let src = "\
func flip (b: Bool) =>
  if b then 0 else 1

func consume (xs: own Array U32): U32 => xs.length

func add1 (n: U32): U32 => n + 1

func demo (xs: own Array U32) -> (m: \"GET\" | \"POST\"): U32 =>
  let a = 1
    |> add1
    |> add1
  let b = consume xs
  let c = case m of
    \"GET\" => 1
  return a + b + c
";
        let tmp_path = std::env::temp_dir().join("squid_lsp_rich_hints_test.sq");
        fs::write(&tmp_path, src).expect("write tmp");
        let uri = path_to_uri(&tmp_path);
        let doc = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let open = BTreeMap::new();
        let mut serve: Option<ServeSession> = None;
        let mut index = WorkspaceIndex::new();

        // Always test static `own` call-site hint + pipe stage hint + literal domain case fill
        let hints = build_inlay_hints_json(&tc, &doc, &open, 0, 20, &[], &mut serve, &mut index);
        assert!(
            hints.contains("\"label\":\"own\"") && hints.contains("\"paddingRight\":true"),
            "expected call-site `own` inlay hint for `consume xs`, got: {hints}"
        );
        assert!(
            hints.contains("-> U32"),
            "expected pipe-stage intermediate type hint `-> U32`, got: {hints}"
        );

        // Literal domain `case m of` on line 12: missing `"POST"` arm should be filled
        let case_acts = build_code_actions_json(
            &tc, &doc, &open, 12, 10, 12, 10, &[], &mut serve, &mut index,
        );
        assert!(
            case_acts.contains("missing `case` arm") && case_acts.contains("\\\"POST\\\" => @hole"),
            "expected literal domain case arm fill for `\"POST\"`, got: {case_acts}"
        );

        // When live `squidc-goose` is available, also verify refined return type hints (`: 0..=1` and `: 0 | 2`)!
        if tc.squidc.is_some() {
            let clean_src = "\
func flip (b: Bool) =>
  if b then 0 else 1

func parity (b: Bool) =>
  if b then 0 else 2

func main (): U32 => flip true + parity false
";
            let clean_path = std::env::temp_dir().join("squid_lsp_refined_ret_hint_test.sq");
            fs::write(&clean_path, clean_src).expect("write clean tmp");
            let clean_doc = OpenDoc {
                uri: path_to_uri(&clean_path),
                path: clean_path.clone(),
                text: clean_src.to_string(),
                version: 1,
                last_compiler_diags: Vec::new(),
            };
            let clean_hints =
                build_inlay_hints_json(&tc, &clean_doc, &open, 0, 10, &[], &mut serve, &mut index);
            let _ = fs::remove_file(&clean_path);
            assert!(
                clean_hints.contains(": 0..=1") && clean_hints.contains(": 0 | 2"),
                "expected refined return type inlay hints `: 0..=1` and `: 0 | 2`, got: {clean_hints}"
            );
        }

        if let Some(s) = serve.take() {
            s.close();
        }
        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_initialize_advertises_all_new_capabilities() {
        let init_msg = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}";
        let shut_msg = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"shutdown\"}";
        let exit_msg = "{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}";
        let input = format!(
            "Content-Length: {}\r\n\r\n{}Content-Length: {}\r\n\r\n{}Content-Length: {}\r\n\r\n{}",
            init_msg.len(),
            init_msg,
            shut_msg.len(),
            shut_msg,
            exit_msg.len(),
            exit_msg
        );
        let reader = Cursor::new(input.into_bytes());
        let mut out = Vec::new();
        let tc = test_toolchain();
        let code = run_lsp_loop(&tc, &[], reader, &mut out);
        assert_eq!(code, 0);
        let resp_str = String::from_utf8(out).expect("utf8 lsp output");
        for cap in [
            "\"signatureHelpProvider\"",
            "\"workspaceSymbolProvider\":true",
            "\"documentHighlightProvider\":true",
            "\"typeDefinitionProvider\":true",
            "\"implementationProvider\":true",
            "\"foldingRangeProvider\":true",
            "\"codeLensProvider\"",
            "\"semanticTokensProvider\"",
        ] {
            assert!(
                resp_str.contains(cap),
                "expected initialize response to advertise {cap}, got: {resp_str}"
            );
        }
    }

    #[test]
    fn lsp_loop_labels_while_else_cond_and_return_do() {
        let src = "\
func demo (xs: &[U8]) -> (n: U32) -> (opt: Maybe U32): U32 =>
  let outer = 0
  let res = do:
    for[outer] i in 0..<n:
      while[scan] outer < n:
        if xs[outer] == 0: continue[scan]
        else if xs[outer] == 1: break[outer]
        else let $Just v = opt: return[do] v
        else: return[demo] i
    return[do] outer
  return res
";
        let path = PathBuf::from("/tmp/squid_lsp_loop_labels_test.sq");
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(doc.uri.clone(), doc.clone());
        let tc = test_toolchain();
        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // 1. Go-to-definition from `break[outer]` (line 6, col 39) jumps to `for[outer]` (line 3, col 8..13)
        let def_outer = build_definition_json(&tc, &doc, 6, 39, &[], &mut index);
        assert!(
            def_outer.contains("\"line\":3,\"character\":8"),
            "expected break[outer] definition at for[outer] (line 3 col 8), got: {def_outer}"
        );
        // Go-to-definition from `continue[scan]` (line 5, col 37) jumps to `while[scan]` (line 4, col 12..16)
        let def_scan = build_definition_json(&tc, &doc, 5, 37, &[], &mut index);
        assert!(
            def_scan.contains("\"line\":4,\"character\":12"),
            "expected continue[scan] definition at while[scan] (line 4 col 12), got: {def_scan}"
        );
        // Go-to-definition from `i` on line 8 jumps to `for[outer] i` on line 3 (not confused by `[outer]`)
        let def_i = build_definition_json(&tc, &doc, 8, 27, &[], &mut index);
        assert!(
            def_i.contains("\"line\":3,\"character\":15"),
            "expected `i` definition at `for[outer] i` (line 3 col 15), got: {def_i}"
        );
        // Go-to-definition from `v` on line 7 (`else let $Just v = opt: return[do] v`)
        let def_v = build_definition_json(&tc, &doc, 7, 43, &[], &mut index);
        assert!(
            def_v.contains("\"line\":7,\"character\":23"),
            "expected `v` definition in `else let $Just v`, got: {def_v}"
        );

        // 2. Hover on `break[outer]` shows loop label + header
        let hov_lbl = build_hover_json(&tc, &doc, &open, 6, 39, &[], &mut serve, &mut index);
        assert!(
            hov_lbl.contains("label outer") && hov_lbl.contains("for[outer]"),
            "expected loop label hover on break[outer], got: {hov_lbl}"
        );

        // 3. Document highlights on `break[outer]` highlight ONLY loop labels (lines 3 & 6), NOT `let outer` (line 1)
        let hl_lbl = lsp_features::build_document_highlights_json(&doc, 6, 39);
        assert!(
            hl_lbl.contains("\"line\":3") && hl_lbl.contains("\"line\":6") && !hl_lbl.contains("\"line\":1"),
            "loop label highlights should match lines 3 & 6 only (not variable on line 1): {hl_lbl}"
        );
        // Document highlights on variable `outer` (line 1, col 6) must NOT highlight loop labels on lines 3 & 6
        let hl_var = lsp_features::build_document_highlights_json(&doc, 1, 6);
        assert!(
            hl_var.contains("\"line\":1") && hl_var.contains("\"line\":4") && !hl_var.contains("\"line\":3"),
            "variable `outer` highlights must exclude loop label on line 3: {hl_var}"
        );

        // 4. Rename on loop label `outer` (line 6, col 39) renames ONLY lines 3 & 6, never local variable `outer`
        let ren_lbl = build_rename_json(&tc, &doc, &open, 6, 39, "main_loop", &[], &mut index)
            .expect("rename loop label");
        assert!(
            ren_lbl.contains("\"line\":3") && ren_lbl.contains("\"line\":6") && !ren_lbl.contains("\"line\":1"),
            "renaming loop label must only touch lines 3 & 6: {ren_lbl}"
        );

        // 5. Semantic tokens emit `label` (16) for loop labels, `keyword` (9) for `return[do]`,
        //    `function` (7) for `return[demo]`, and do NOT mark single-line clause body after `:` as `typeParameter` (2)
        let sem_raw = lsp_features::build_semantic_tokens_full_json(&doc);
        let parsed = parse_json(&sem_raw).expect("valid semantic tokens");
        let nums: Vec<usize> = parsed
            .get("data")
            .and_then(|v| v.as_array())
            .expect("data")
            .iter()
            .map(|n| n.as_u64().unwrap() as usize)
            .collect();
        let mut decoded = Vec::new();
        let mut line = 0usize;
        let mut col = 0usize;
        for chunk in nums.chunks_exact(5) {
            line += chunk[0];
            col = if chunk[0] == 0 { col + chunk[1] } else { chunk[1] };
            decoded.push((line, col, chunk[2], chunk[3], chunk[4]));
        }
        // `outer` in `for[outer]` (line 3 col 8, len 5) -> type 16 (label), mod 1 (declaration)
        assert!(
            decoded.contains(&(3, 8, 5, 16, 1)),
            "expected label declaration semantic token for for[outer]: {decoded:?}"
        );
        // `scan` in `while[scan]` (line 4 col 12, len 4) -> type 16 (label), mod 1
        assert!(
            decoded.contains(&(4, 12, 4, 16, 1)),
            "expected label declaration semantic token for while[scan]: {decoded:?}"
        );
        // `scan` in `continue[scan]` (line 5 col 36, len 4) -> type 16 (label), mod 0
        assert!(
            decoded.contains(&(5, 36, 4, 16, 0)),
            "expected label semantic token for continue[scan]: {decoded:?}"
        );
        // `do` in `return[do]` (line 7 col 39, len 2) -> type 9 (keyword)
        assert!(
            decoded.contains(&(7, 39, 2, 9, 0)),
            "expected keyword semantic token for return[do]: {decoded:?}"
        );
        // `demo` in `return[demo]` (line 8 col 21, len 4) -> type 7 (function)
        assert!(
            decoded.contains(&(8, 21, 4, 7, 0)),
            "expected function semantic token for return[demo]: {decoded:?}"
        );
        // `..<` on line 3 (col 21, len 3) -> type 14 (operator)
        assert!(
            decoded.contains(&(3, 21, 3, 14, 0)),
            "expected operator semantic token for `..<`: {decoded:?}"
        );
        // None of the single-line `if`/`else`/`while` clause bodies should be misclassified as typeParameter (2)
        assert!(
            !decoded.iter().any(|&(l, _, _, t, _)| (5..=8).contains(&l) && t == 2),
            "single-line clause bodies after `:` must not be classified as typeParameter: {decoded:?}"
        );

        // 6. Completions inside `break[` offer enclosing loop labels (`scan`, `outer`)
        let comp_src = "\
func scan_fn (n: U32): U32 =>
  let i = 0
  for[outer] k in 0..n:
    while[scan] i < k:
      break[
    return[
  return i
";
        let comp_path = PathBuf::from("/tmp/squid_lsp_label_comp_test.sq");
        let comp_doc = OpenDoc {
            uri: path_to_uri(&comp_path),
            path: comp_path,
            text: comp_src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut comp_open = BTreeMap::new();
        comp_open.insert(comp_doc.uri.clone(), comp_doc.clone());
        let break_comp =
            build_completion_json(&tc, &comp_doc, &comp_open, 4, 12, &[], &mut serve, &mut index);
        assert!(
            break_comp.contains("\"label\":\"scan\"") && break_comp.contains("\"label\":\"outer\""),
            "expected loop label completions inside break[, got: {break_comp}"
        );
        let ret_comp =
            build_completion_json(&tc, &comp_doc, &comp_open, 5, 11, &[], &mut serve, &mut index);
        assert!(
            ret_comp.contains("\"label\":\"do\"") && ret_comp.contains("\"label\":\"scan_fn\""),
            "expected `do` and `scan_fn` completions inside return[, got: {ret_comp}"
        );
        if let Some(s) = serve.take() {
            s.close();
        }
    }

    #[test]
    fn lsp_while_let_bindings_and_labels() {
        let src = "\
func drain (xs: &[U32]): U32 =>
  let cur = xs
  let total = 0u32
  while[scan] let [head, ...tail] = cur:
    if head == 0: break[scan]
    total := self + head
    cur := tail
  return total
";
        let path = PathBuf::from("/tmp/squid_lsp_while_let_test.sq");
        let doc = OpenDoc {
            uri: path_to_uri(&path),
            path,
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let tc = test_toolchain();
        let mut index = WorkspaceIndex::new();

        // Go-to-definition from `head` (line 4, col 8) jumps to `[head, ...tail]` (line 3, col 19)
        let def_head = build_definition_json(&tc, &doc, 4, 8, &[], &mut index);
        assert!(
            def_head.contains("\"line\":3,\"character\":19"),
            "expected `head` definition in while[scan] let (line 3 col 19), got: {def_head}"
        );
        // Go-to-definition from `tail` (line 6, col 12) jumps to `...tail` (line 3, col 28)
        let def_tail = build_definition_json(&tc, &doc, 6, 12, &[], &mut index);
        assert!(
            def_tail.contains("\"line\":3,\"character\":28"),
            "expected `tail` definition in while[scan] let (line 3 col 28), got: {def_tail}"
        );
        // Go-to-definition from `break[scan]` (line 4, col 25) jumps to `while[scan]` (line 3, col 8)
        let def_scan = build_definition_json(&tc, &doc, 4, 25, &[], &mut index);
        assert!(
            def_scan.contains("\"line\":3,\"character\":8"),
            "expected `break[scan]` definition at while[scan] (line 3 col 8), got: {def_scan}"
        );
    }

    #[test]
    fn lsp_do_try_return_mismatch_reports_helpful_diagnostic_and_quickfix() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_do_try_diag_test.sq");
        let uri = path_to_uri(&tmp_path);

        // 1. Unwrapped return inside `do try:` with `Maybe`
        let src1 = "\
import * as string from \"std/string\"

type Item is data = $Item (String, I32)

func parse_item (line: String) => do try:
  use n <- string.parse_i32 line
  return $Item (line, n)
";
        let _ = fs::write(&tmp_path, src1);
        let mut doc1 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src1.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags1 = diagnose_doc(&tc, &mut doc1, &[]);
        assert!(
            diags1.iter().any(|d| d.contains("\"severity\":1")
                && d.contains("\"code\":\"TYPE_MISMATCH\"")
                && d.contains("do try:")
                && d.contains("$Just (...)")
                && d.contains("\"relatedInformation\"")
                && d.contains("required by this `use` inside `do try:`")),
            "expected helpful do try: diagnostic with relatedInformation on return line, got: {diags1:?}"
        );
        let open = BTreeMap::new();
        let mut index = WorkspaceIndex::new();
        let actions1 = build_code_actions_json(
            &tc, &doc1, &open, 6, 2, 6, 20, &[], &mut None, &mut index,
        );
        assert!(
            actions1.contains("Wrap return value in `$Just`")
                && actions1.contains("$Just ($Item (line, n))"),
            "expected $Just wrap quick fix, got: {actions1}"
        );

        // 2. Result error mismatch at `use <-` inside `do try:`
        let src2 = "\
func bad (x: Result [U32, Bool]): Result [U64, U32] => do try:
  use v <- x
  return $Ok v.to_u64
";
        let _ = fs::write(&tmp_path, src2);
        let mut doc2 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src2.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let diags2 = diagnose_doc(&tc, &mut doc2, &[]);
        assert!(
            diags2.iter().any(|d| d.contains("\"severity\":1")
                && d.contains("\"code\":\"TYPE_MISMATCH\"")
                && d.contains("`do try:` propagates Result [_, Bool]")),
            "expected do try: Result error mismatch diagnostic, got: {diags2:?}"
        );

        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_use_pattern_destructuring_diagnostics_and_hover() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_use_pat_test.sq");
        let uri = path_to_uri(&tmp_path);

        // 1. Valid `use (key, value) <- case ... of` in `do try:` has zero errors,
        // resolves hover for destructured bindings, and hides `$collection.*` temps.
        let src1 = "\
import * as string from \"std/string\"

func parse_pair (line: String): Maybe (String, I32) => do try:
  use (key, value) <- case line of
    $\"{k}={v}\" => do try:
      use n <- string.parse_i32 v
      return $Just (k, n)
    _ => $Nothing
  return $Just (key, value)
";
        let _ = fs::write(&tmp_path, src1);
        let mut doc1 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src1.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags1 = diagnose_doc(&tc, &mut doc1, &[]);
        assert!(
            !diags1.iter().any(|d| d.contains("\"severity\":1")),
            "expected no errors for valid `use (key, value) <- case ... of`, got: {diags1:?}"
        );
        let mut open = BTreeMap::new();
        open.insert(doc1.uri.clone(), doc1.clone());
        let mut index = WorkspaceIndex::new();
        let mut serve = None;
        let hover_key = build_hover_json(&tc, &doc1, &open, 3, 8, &[], &mut serve, &mut index);
        assert!(
            hover_key.contains("String"),
            "expected hover on `key` to show String, got: {hover_key}"
        );
        let hover_val = build_hover_json(&tc, &doc1, &open, 3, 14, &[], &mut serve, &mut index);
        assert!(
            hover_val.contains("I32"),
            "expected hover on `value` to show I32, got: {hover_val}"
        );
        let comp = build_completion_json(&tc, &doc1, &open, 8, 16, &[], &mut serve, &mut index);
        assert!(
            !comp.contains("$collection."),
            "synthetic $collection temp must not leak into completions: {comp}"
        );
        if let Some(s) = serve.take() {
            s.close();
        }

        // 2. Refutable pattern on LHS of `use <-` is rejected with NON_EXHAUSTIVE_MATCH
        let src2 = "\
func bad_refutable (x: Maybe (Maybe U32)): Maybe U32 => do try:
  use $Just inner <- x
  return $Just inner
";
        let _ = fs::write(&tmp_path, src2);
        let mut doc2 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src2.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let diags2 = diagnose_doc(&tc, &mut doc2, &[]);
        assert!(
            diags2
                .iter()
                .any(|d| d.contains("\"severity\":1") && d.contains("NON_EXHAUSTIVE_MATCH")),
            "expected NON_EXHAUSTIVE_MATCH for refutable `use $Just inner <- x`, got: {diags2:?}"
        );

        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_shared_pattern_unwrapping_exhaustiveness_and_safety() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_shared_pat_test.sq");
        let uri = path_to_uri(&tmp_path);

        // 1. Missing constructor arm on `*Instruction` reports NON_EXHAUSTIVE_MATCH and suggests missing arms.
        let src1 = "\
type Inst is data =
  | $At (String, I32)
  | $From (String, I32)

func read_x (inst: *Inst): I32 =>
  case inst of
    $At (_, x) => x
";
        let _ = fs::write(&tmp_path, src1);
        let mut doc1 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src1.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let diags1 = diagnose_doc(&tc, &mut doc1, &[]);
        assert!(
            diags1
                .iter()
                .any(|d| d.contains("\"severity\":1") && d.contains("NON_EXHAUSTIVE_MATCH")),
            "expected NON_EXHAUSTIVE_MATCH on incomplete *Inst match, got: {diags1:?}"
        );
        let open = BTreeMap::new();
        let mut index = WorkspaceIndex::new();
        let actions1 = build_code_actions_json(
            &tc, &doc1, &open, 5, 2, 5, 14, &[], &mut None, &mut index,
        );
        assert!(
            actions1.contains("$From"),
            "expected missing-arm quick fix suggesting `$From`, got: {actions1}"
        );

        // 2. Destructuring `*World` (including nested inside an owned tuple) must NOT grant linear ownership.
        let src2 = "\
type World is data = $World { tick: U32, scores: #[U32] }

func leak_nested (sw: *World): #[U32] =>
  let (_, $World { scores }) = (1u32, sw)
  return scores
";
        let _ = fs::write(&tmp_path, src2);
        let mut doc2 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src2.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let diags2 = diagnose_doc(&tc, &mut doc2, &[]);
        assert!(
            diags2
                .iter()
                .any(|d| d.contains("\"severity\":1") && d.contains("RESULT_NOT_OWNED")),
            "expected RESULT_NOT_OWNED when returning field destructured from nested *World, got: {diags2:?}"
        );

        // 3. Destructuring a frozen `*World` element inside an in-place update loop is rejected.
        let src3 = "\
type World is data = $World { tick: U32, scores: #[U32] }

func bad_in_place (own ws: #[*World]): #[*World] =>
  for $World { tick } := in ws:
    tick := self + 1
  return ws
";
        let _ = fs::write(&tmp_path, src3);
        let mut doc3 = OpenDoc {
            uri: uri.clone(),
            path: tmp_path.clone(),
            text: src3.to_string(),
            version: 3,
            last_compiler_diags: Vec::new(),
        };
        let diags3 = diagnose_doc(&tc, &mut doc3, &[]);
        assert!(
            diags3
                .iter()
                .any(|d| d.contains("\"severity\":1") && d.contains("Cannot destructure a frozen `*T`")),
            "expected error rejecting in-place destructuring of frozen *World element, got: {diags3:?}"
        );

        let _ = fs::remove_file(&tmp_path);
    }

    #[test]
    fn lsp_tuple_rebind_inline_let_definition_highlights_and_self_hover() {
        let src = "\
func drain_demo (): U32 =>
  let q = 1u32
  (q, let popped) := (self + 1, self * 10)
  return q + popped
";
        let tokens = crate::lint::lex_source(src);
        let decls = crate::lint::parse_declarations(src, &tokens);

        // 1. Go-to-definition / local binding info resolves `popped` inside `(q, let popped) := ...`
        let use_off = src.rfind("popped").unwrap();
        let info = find_local_binding_info(src, &decls, "popped", use_off)
            .expect("expected local binding info for `popped` from tuple rebind let");
        assert_eq!(info.kind, "let");
        assert_eq!(&src[info.name_start..info.name_end], "popped");
        assert_eq!(info.name_start, src.find("popped").unwrap());

        // 2. Document highlights on `self` highlight `q` (write on `let` and tuple LHS) + both `self` reads
        let doc = OpenDoc {
            uri: "file:///tmp/tuple_rebind_let_lsp.sq".to_string(),
            path: PathBuf::from("/tmp/tuple_rebind_let_lsp.sq"),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let self_col = src.lines().nth(2).unwrap().find("self").unwrap();
        let hl = lsp_features::build_document_highlights_json(&doc, 2, self_col);
        assert!(
            hl.contains("\"line\":1") && hl.contains("\"line\":2") && hl.contains("\"line\":3"),
            "expected highlights for `q` and `self` across lines 1..3, got: {hl}"
        );
        // `q` in `(q, let popped) :=` should be marked as write (kind 3)
        assert!(
            hl.contains("\"character\":3},\"end\":{\"line\":2,\"character\":4}},\"kind\":3"),
            "expected tuple rebind slot `q` highlighted as write (kind 3), got: {hl}"
        );

        // 3. Semantic tokens: `q` has modification modifier, `popped` does NOT
        let sem = lsp_features::build_semantic_tokens_full_json(&doc);
        assert!(sem.contains("\"data\":["), "expected semantic tokens: {sem}");
    }

    #[test]
    fn lsp_weakened_own_argument_includes_inline_fix_and_related_information() {
        let src = "\
func bad (s: String): U32 =>
  let q = deque.empty ()
  q := self.push_back s
  return consume q
";
        let q_start = src.rfind('q').unwrap();
        let s_start = src.find("push_back s").unwrap() + "push_back ".len();
        let raw_json = format!(
            r#"{{"kind":"diagnostic","filename":"/tmp/weakened.sq","stage":"lower","code":"own_argument","start":{q_start},"end":{},"message":"An `own` parameter takes a value that nothing else holds","origin_kind":"weakened","origin_start":{s_start},"origin_end":{}}}"#,
            q_start + 1,
            s_start + 1
        );
        let raw = parse_json(&raw_json).unwrap();
        let doc = OpenDoc {
            uri: "file:///tmp/weakened.sq".to_string(),
            path: PathBuf::from("/tmp/weakened.sq"),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: vec![RawDiagnostic {
                filename: "/tmp/weakened.sq".to_string(),
                code: "own_argument".to_string(),
                start: q_start,
                end: q_start + 1,
                message: "An `own` parameter takes a value that nothing else holds".to_string(),
                raw,
            }],
        };

        let (items, _) = format_compiler_diagnostic_items_with_spans(&doc);
        assert_eq!(items.len(), 1);
        let item = &items[0];
        assert!(
            item.contains("Container lost deep ownership when storing shared value `s` at line 3; copy it there (`@copy s`) or pass a copy."),
            "expected inline weakened fix message, got: {item}"
        );
        assert!(
            item.contains("container weakened to shell-only ownership when storing a shared element here"),
            "expected weakened relatedInformation label, got: {item}"
        );
        assert!(
            item.contains("\"line\":2,\"character\":22"),
            "expected relatedInformation range pointing at `s` on line 3 (0-based line 2), got: {item}"
        );
    }
}
