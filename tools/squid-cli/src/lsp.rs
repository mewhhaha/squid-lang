#![forbid(unsafe_code)]

use crate::diag::{JsonValue, RawDiagnostic, json_escape, parse_compiler_diagnostics, parse_json};
use crate::doc::{DocModule, query_doc_modules};
use crate::fmt::format_source;
use crate::lint::{
    self, ImportKind, LintSeverity, LintTag, ParsedDecl, ParsedImport, import_insert_offset,
    lex_source, lint_source, parse_declarations, parse_imports,
};
use crate::{Toolchain, discover_squid_json, fill_project_defaults, run_squidc};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::SystemTime;

const KEYWORDS: &[&str] = &[
    "func", "const", "let", "io", "type", "is", "data", "effect", "contract", "opaque", "import",
    "from", "as", "private", "own", "return", "if", "then", "else", "case", "of", "for", "in",
    "ever", "break", "continue", "use", "handler", "true", "false", "and", "or", "not", "self",
    "where", "implement", "do", "fork", "freeze", "layer", "spark", "test",
];

const BUILTIN_TYPES: &[&str] = &[
    "Unit",
    "Bool",
    "U8",
    "U32",
    "I32",
    "U64",
    "I64",
    "F32",
    "F64",
    "Text",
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
    (word, qualifier)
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
// Persistent `squidc serve-project` client for native type-aware completions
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

struct NativeCompletionItem {
    label: String,
    insert_text: String,
    kind: String,
    detail: Option<String>,
    match_rank: String,
}

struct NativeCompletionReply {
    replace_start: usize,
    replace_end: usize,
    items: Vec<NativeCompletionItem>,
    truncated: bool,
}

struct ServeSession {
    child: Child,
    stdin: ChildStdin,
    stdout: ChildStdout,
    entry: PathBuf,
    epoch: String,
    revision: u64,
    next_id: u32,
    snapshot: u32,
    supports_completion: bool,
}

impl ServeSession {
    fn read_frame(stdout: &mut ChildStdout) -> Result<(JsonValue, Vec<u8>), String> {
        let mut header = [0u8; 8];
        stdout
            .read_exact(&mut header)
            .map_err(|e| format!("serve-project header read failed: {e}"))?;
        let meta_len = u32::from_le_bytes([header[0], header[1], header[2], header[3]]) as usize;
        let payload_len =
            u32::from_le_bytes([header[4], header[5], header[6], header[7]]) as usize;
        if meta_len == 0 || meta_len > 16 * 1024 * 1024 || payload_len > 64 * 1024 * 1024 {
            return Err("serve-project frame size out of bounds".to_string());
        }
        let mut meta_bytes = vec![0u8; meta_len];
        stdout
            .read_exact(&mut meta_bytes)
            .map_err(|e| format!("serve-project metadata read failed: {e}"))?;
        let mut payload = vec![0u8; payload_len];
        if payload_len > 0 {
            stdout
                .read_exact(&mut payload)
                .map_err(|e| format!("serve-project payload read failed: {e}"))?;
        }
        let meta_str =
            String::from_utf8(meta_bytes).map_err(|e| format!("serve-project invalid utf8: {e}"))?;
        let json = parse_json(&meta_str)?;
        Ok((json, payload))
    }

    fn write_frame(stdin: &mut ChildStdin, meta: &str, payload: &[u8]) -> Result<(), String> {
        let mut header = [0u8; 8];
        let meta_bytes = meta.as_bytes();
        header[0..4].copy_from_slice(&(meta_bytes.len() as u32).to_le_bytes());
        header[4..8].copy_from_slice(&(payload.len() as u32).to_le_bytes());
        stdin
            .write_all(&header)
            .and_then(|_| stdin.write_all(meta_bytes))
            .and_then(|_| {
                if payload.is_empty() {
                    Ok(())
                } else {
                    stdin.write_all(payload)
                }
            })
            .and_then(|_| stdin.flush())
            .map_err(|e| format!("serve-project write failed: {e}"))
    }

    fn open(tc: &Toolchain, entry: &Path, extra_opts: &[String]) -> Result<Self, String> {
        let Some(squidc) = tc.squidc.as_deref() else {
            return Err("squidc not available".to_string());
        };
        let abs_entry = fs::canonicalize(entry).unwrap_or_else(|_| entry.to_path_buf());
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

        let (hello, _) = Self::read_frame(&mut stdout)?;
        if hello.get("kind").and_then(|v| v.as_str()) != Some("hello") {
            let _ = child.kill();
            let _ = child.wait();
            return Err("unexpected serve-project hello".to_string());
        }
        let supports_completion = hello
            .get("capabilities")
            .and_then(|v| v.as_array())
            .is_some_and(|caps| {
                caps.iter()
                    .any(|c| c.as_str() == Some("editor-completion-v1"))
            });

        let prelude_json = match &resolved.prelude {
            Some(p) => {
                let abs = fs::canonicalize(p).unwrap_or_else(|_| PathBuf::from(p));
                json_escape(&abs.to_string_lossy())
            }
            None => "null".to_string(),
        };
        let std_abs = fs::canonicalize(&resolved.std_root)
            .unwrap_or_else(|_| PathBuf::from(&resolved.std_root));
        let imports_json: Vec<String> = resolved
            .aliases
            .iter()
            .map(|(prefix, root)| {
                let abs = fs::canonicalize(root).unwrap_or_else(|_| PathBuf::from(root));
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
        Self::write_frame(&mut stdin, &open_meta, &[])?;
        let (reply, _) = Self::read_frame(&mut stdout)?;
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
            entry: abs_entry,
            epoch,
            revision,
            next_id: 2,
            snapshot: 1,
            supports_completion,
        })
    }

    fn complete(
        &mut self,
        filename: &Path,
        byte_pos: usize,
        open_docs: &BTreeMap<String, OpenDoc>,
    ) -> Result<NativeCompletionReply, String> {
        if !self.supports_completion {
            return Err("compiler does not advertise editor-completion-v1".to_string());
        }
        let abs_file = fs::canonicalize(filename).unwrap_or_else(|_| filename.to_path_buf());
        let mut ranges = Vec::new();
        let mut payload = Vec::new();
        let mut seen_paths = BTreeSet::new();

        for doc in open_docs.values() {
            let doc_abs = fs::canonicalize(&doc.path).unwrap_or_else(|_| doc.path.clone());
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

        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1).max(2);
        let snap = self.snapshot;
        self.snapshot = self.snapshot.wrapping_add(1).max(1);

        let meta = format!(
            "{{\"kind\":\"complete\",\"id\":{id},\"epoch\":{},\"revision\":{},\"snapshot\":{snap},\"filename\":{},\"position\":{byte_pos},\"sources\":[{}]}}",
            json_escape(&self.epoch),
            self.revision,
            json_escape(&abs_file.to_string_lossy()),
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
                    .map(|s| s.to_string());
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
            items,
            truncated,
        })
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

impl Drop for ServeSession {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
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
            decls,
        };
        self.cache.insert(canon, module.clone());
        Some(module)
    }

    /// Collect all importable modules visible from `current_file` (std/, configured aliases,
    /// and sibling/nearby `.sq` files).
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

    /// Resolve an import path string (e.g. `"std/text"`, `"./foo"`) relative to `current_file`.
    fn resolve_import_path(
        &mut self,
        tc: &Toolchain,
        current_file: &Path,
        import_path: &str,
        extra_opts: &[String],
    ) -> Option<IndexedModule> {
        let resolved = resolve_project_opts(tc, current_file, extra_opts);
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
        if !candidate.is_file() {
            return None;
        }
        self.load_module(&candidate, import_path)
    }
}

/// Build an LSP TextEdit (as JSON string) that imports `symbol` from `import_path`
/// either by merging into an existing `import { ... } from "import_path"` or by
/// inserting a new `import { symbol } from "import_path"` line at the top of the file.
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
            if bindings.iter().any(|b| b.local_name == symbol || b.original_name == symbol) {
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

/// Build an LSP TextEdit (as JSON string) that inserts `import * as alias from "import_path"`.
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
    let tmp = parent.join(format!(".squid-lsp-{}-{}.sq", stem, std::process::id()));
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

fn compiler_diagnostics_for(
    tc: &Toolchain,
    doc: &OpenDoc,
    extra_opts: &[String],
) -> Vec<RawDiagnostic> {
    with_temp_overlay(doc, |target| {
        let mut opts = extra_opts.to_vec();
        fill_project_defaults(tc, target, &mut opts);
        let mut args = vec![
            "check-project".to_string(),
            target.to_string_lossy().into_owned(),
        ];
        args.extend(opts);
        let Ok(res) = run_squidc(tc, &args) else {
            return Vec::new();
        };
        if res.success {
            return Vec::new();
        }
        let target_str = target.to_string_lossy();
        let doc_str = doc.path.to_string_lossy();
        parse_compiler_diagnostics(&res.stdout)
            .into_iter()
            .filter(|d| {
                if d.code == "no_entry" || d.message.contains("exports nothing") {
                    return false;
                }
                d.filename.is_empty()
                    || d.filename == target_str.as_ref()
                    || d.filename == doc_str.as_ref()
            })
            .collect()
    })
}

fn diagnose_doc(
    tc: &Toolchain,
    doc: &mut OpenDoc,
    extra_opts: &[String],
) -> Vec<String> {
    let compiler_diags = compiler_diagnostics_for(tc, doc, extra_opts);
    doc.last_compiler_diags = compiler_diags.clone();

    let mut out = Vec::new();
    for d in &compiler_diags {
        let range = format_utf16_range(&doc.text, d.start, d.end);
        let code_upper = d.code.to_ascii_uppercase();
        out.push(format!(
            "{{\"range\":{range},\"severity\":1,\"code\":{},\"source\":\"squid\",\"message\":{}}}",
            json_escape(&code_upper),
            json_escape(&d.message)
        ));
    }

    // Append static lint warnings (unused imports/locals/params/private decls, dead paths, etc.)
    for ld in lint_source(&doc.text) {
        let range = format_utf16_range(&doc.text, ld.start, ld.end);
        let severity = match ld.severity {
            LintSeverity::Warning => 2,
            LintSeverity::Hint => 4,
        };
        let tags_part = match ld.tag {
            Some(LintTag::Unnecessary) => ",\"tags\":[1]",
            None => "",
        };
        out.push(format!(
            "{{\"range\":{range},\"severity\":{severity}{tags_part},\"code\":{},\"source\":\"squid-lint\",\"message\":{}}}",
            json_escape(ld.code),
            json_escape(&ld.message)
        ));
    }

    out
}

// ---------------------------------------------------------------------------
// Hover, Go-to-Definition & Document Symbols
// ---------------------------------------------------------------------------

fn doc_modules_for(tc: &Toolchain, doc: &OpenDoc, extra_opts: &[String]) -> Vec<DocModule> {
    with_temp_overlay(doc, |target| {
        query_doc_modules(tc, target, true, extra_opts)
            .map(|(m, _)| m)
            .unwrap_or_default()
    })
}

fn format_decl_hover_markdown(decl: &ParsedDecl, origin: Option<&str>) -> String {
    let mut md = format!("```squid\n{}\n```", decl.signature);
    if let Some(mod_path) = origin {
        md.push_str(&format!("\n\n*from `{mod_path}`*"));
    }
    if !decl.doc.is_empty() {
        md.push_str("\n\n");
        md.push_str(&decl.doc);
    }
    md
}

fn build_hover_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    line: usize,
    col: usize,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, qual) = word_at_byte(&doc.text, off);
    if word.is_empty() {
        return "null".to_string();
    }

    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);
    let local_decls = parse_declarations(&doc.text, &tokens);

    // 1. Qualified lookup (`alias.symbol`) via parsed imports
    if let Some(q) = &qual {
        for imp in &imports {
            if let ImportKind::Namespace { alias, .. } = &imp.kind
                && alias == q
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                && let Some(d) = m
                    .decls
                    .iter()
                    .find(|d| !d.is_private && (d.name == word || d.constructors.iter().any(|c| c.name == word)))
            {
                let md = format_decl_hover_markdown(d, Some(&imp.path));
                return format!(
                    "{{\"contents\":{{\"kind\":\"markdown\",\"value\":{}}}}}",
                    json_escape(&md)
                );
            }
        }
    } else {
        // 2. Local declaration or local constructor
        if let Some(d) = local_decls
            .iter()
            .find(|d| d.name == word || d.constructors.iter().any(|c| c.name == word))
        {
            let md = format_decl_hover_markdown(d, None);
            return format!(
                "{{\"contents\":{{\"kind\":\"markdown\",\"value\":{}}}}}",
                json_escape(&md)
            );
        }
        // 3. Named import lookup (`import { word } from "..."`)
        for imp in &imports {
            if let ImportKind::Named { bindings, .. } = &imp.kind
                && let Some(b) = bindings.iter().find(|b| b.local_name == word)
                && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                && let Some(d) = m
                    .decls
                    .iter()
                    .find(|d| !d.is_private && d.name == b.original_name)
            {
                let md = format_decl_hover_markdown(d, Some(&imp.path));
                return format!(
                    "{{\"contents\":{{\"kind\":\"markdown\",\"value\":{}}}}}",
                    json_escape(&md)
                );
            }
        }
    }

    // 4. Fallback to compiler `doc-project` (covers prelude + inferred types)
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
                let mut md = format!("```squid\n{}\n```", item.signature);
                if !item.doc.is_empty() {
                    md.push_str("\n\n");
                    md.push_str(&item.doc);
                }
                return format!(
                    "{{\"contents\":{{\"kind\":\"markdown\",\"value\":{}}}}}",
                    json_escape(&md)
                );
            }
        }
    }
    "null".to_string()
}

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

    // Clicking inside an import string literal `"std/text"` jumps to that file
    for imp in &imports {
        if off >= imp.path_start && off <= imp.path_end {
            if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts) {
                return format!(
                    "{{\"uri\":{},\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":0,\"character\":0}}}}}}",
                    json_escape(&path_to_uri(&m.path))
                );
            }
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

    // 2. Local declarations & constructors
    let decls = parse_declarations(&doc.text, &tokens);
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

    // 3. Named imports (`import { word } from "..."`)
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

    // 4. Prelude fallback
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
            "func" => 12,     // Function
            "const" => 14,    // Constant
            "let" => 13,      // Variable
            "type" => 23,     // Struct / ADT
            "effect" => 11,   // Interface
            "contract" => 11, // Interface
            "test" => 12,     // Function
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
// Completions (Native Type-Aware + Import Paths + Auto-Imports)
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

/// Detect if cursor is inside an `import ... from "<prefix>"` string literal
/// or inside `import { <prefix> } from "<path>"`.
enum ImportCursorContext {
    ImportPath {
        prefix: String,
        quote_start: usize,
        quote_end: usize,
    },
    ImportNamedSymbol {
        module_path: String,
        prefix: String,
    },
}

fn detect_import_cursor_context(source: &str, offset: usize) -> Option<ImportCursorContext> {
    let line_start = source[..offset.min(source.len())]
        .rfind('\n')
        .map(|i| i + 1)
        .unwrap_or(0);
    let line_end = source[offset.min(source.len())..]
        .find('\n')
        .map(|i| offset + i)
        .unwrap_or(source.len());
    let line = &source[line_start..line_end];
    if !line.trim_start().starts_with("import ") {
        return None;
    }
    let rel = offset.saturating_sub(line_start);

    // Check if inside `"..."` after `from`
    if let Some(from_idx) = line.find("from ")
        && let Some(q1_rel) = line[from_idx..].find('"')
    {
        let q1 = from_idx + q1_rel;
        if rel > q1 {
            let after_q1 = &line[q1 + 1..];
            let q2 = after_q1
                .find('"')
                .map(|i| q1 + 1 + i)
                .unwrap_or(line.len());
            if rel <= q2 {
                return Some(ImportCursorContext::ImportPath {
                    prefix: line[q1 + 1..rel].to_string(),
                    quote_start: line_start + q1 + 1,
                    quote_end: line_start + q2,
                });
            }
        }
    }

    // Check if inside `import { ... } from "path"`
    if let Some(ob) = line.find('{')
        && let Some(cb) = line.find('}')
        && rel > ob
        && rel <= cb
        && let Some(from_idx) = line[cb..].find("from ")
        && let Some(q1_rel) = line[cb + from_idx..].find('"')
    {
        let q1 = cb + from_idx + q1_rel + 1;
        if let Some(q2_rel) = line[q1..].find('"') {
            let module_path = line[q1..q1 + q2_rel].to_string();
            let (prefix, _, _) = prefix_before_cursor(source, offset);
            return Some(ImportCursorContext::ImportNamedSymbol {
                module_path,
                prefix,
            });
        }
    }

    None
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

    // 1. Special import-statement contexts (`import ... from "..."` and `import { ... } from "..."`)
    if let Some(ctx) = detect_import_cursor_context(&doc.text, off) {
        let mut items = Vec::new();
        match ctx {
            ImportCursorContext::ImportPath {
                prefix,
                quote_start,
                quote_end,
            } => {
                let modules = index.collect_importable_modules(tc, &doc.path, extra_opts);
                let replace_range = format_utf16_range(&doc.text, quote_start, quote_end);
                for (i, m) in modules.iter().enumerate() {
                    if !prefix.is_empty() && !m.import_path.starts_with(prefix.as_str()) {
                        continue;
                    }
                    let sort = format!("{i:03}");
                    items.push(format!(
                        "{{\"label\":{},\"kind\":9,\"detail\":\"module\",\"textEdit\":{{\"range\":{replace_range},\"newText\":{}}},\"sortText\":{}}}",
                        json_escape(&m.import_path),
                        json_escape(&m.import_path),
                        json_escape(&sort)
                    ));
                }
            }
            ImportCursorContext::ImportNamedSymbol {
                module_path,
                prefix,
            } => {
                if let Some(m) = index.resolve_import_path(tc, &doc.path, &module_path, extra_opts)
                {
                    let mut seen = BTreeSet::new();
                    for (i, d) in m.decls.iter().enumerate() {
                        if d.is_private || d.kind == "implement" || d.kind == "test" {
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
        }
        return format!("{{\"isIncomplete\":false,\"items\":[{}]}}", items.join(","));
    }

    let (prefix, prefix_start, qualifier) = prefix_before_cursor(&doc.text, off);
    let is_ctor_trigger =
        prefix_start > 0 && doc.text.as_bytes().get(prefix_start - 1) == Some(&b'$');

    let mut items = Vec::new();
    let mut seen_labels: BTreeSet<String> = BTreeSet::new();
    let mut is_incomplete = false;
    let mut native_succeeded = false;

    // 2. Native type-aware completions via persistent `squidc serve-project`
    if tc.squidc.is_some() {
        let cur_abs = fs::canonicalize(&doc.path).unwrap_or_else(|_| doc.path.clone());
        let needs_reopen = match serve.as_ref() {
            Some(s) => s.entry != cur_abs,
            None => true,
        };
        if needs_reopen {
            if let Some(old) = serve.take() {
                old.close();
            }
            if let Ok(new_sess) = ServeSession::open(tc, &doc.path, extra_opts) {
                *serve = Some(new_sess);
            }
        }
        if let Some(sess) = serve.as_mut() {
            match sess.complete(&doc.path, off, open_docs) {
                Ok(reply) => {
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
                Err(_) => {
                    // Reset broken session so next request starts clean
                    if let Some(old) = serve.take() {
                        old.close();
                    }
                }
            }
        }
    }

    // 3. Fallback / supplement when native serve-project wasn't available or returned nothing
    if !native_succeeded {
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
                                "{{\"label\":{},\"kind\":4,\"detail\":{},\"sortText\":\"050\"}}",
                                json_escape(&c.name),
                                json_escape(&d.signature)
                            ));
                        }
                    }
                } else if (prefix.is_empty() || d.name.starts_with(prefix.as_str()))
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
        }

        // Imported namespace completions when native server is absent
        if let Some(q) = &qualifier {
            for imp in &imports {
                if let ImportKind::Namespace { alias, .. } = &imp.kind
                    && alias == q
                    && let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                {
                    for d in &m.decls {
                        if d.is_private || d.kind == "implement" || d.kind == "test" {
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

    // 4. Auto-Import Completions from stdlib & workspace modules!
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
        // Case 4A: `alias.<prefix>` where `alias` is NOT yet imported and not resolved as a local value
        // (i.e. native completion found no receiver fields/methods on `alias`)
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
                    if d.is_private || d.kind == "implement" || d.kind == "test" {
                        continue;
                    }
                    if d.name.contains('.') {
                        continue;
                    }
                    if !prefix.is_empty() && !d.name.starts_with(prefix.as_str()) {
                        continue;
                    }
                    if !seen_labels.insert(d.name.clone()) {
                        continue;
                    }
                    let kind_num = decl_completion_kind(&d.kind);
                    let detail = format!("{} (auto-import * as {} from \"{}\")", d.signature, m.stem, m.import_path);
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
    } else if !is_ctor_trigger && !prefix.is_empty() {
        // Case 4B: Unqualified symbol auto-imports (`split_w` -> `split_whitespace` + `import { split_whitespace } from "std/text"`)
        let prefix_lower = prefix.to_ascii_lowercase();
        let mut auto_count = 0usize;
        for m in &importable {
            // Also suggest unimported module namespace aliases themselves (`tex` -> `text` + `import * as text from "std/text"`)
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
                if d.is_private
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

    // 5. Keywords and builtin types when unqualified
    if qualifier.is_none() && !is_ctor_trigger {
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
// Code Actions (Auto-Import Quick Fixes + Lint Fixes + Common Error Fixes)
// ---------------------------------------------------------------------------

fn ranges_overlap(a_start: usize, a_end: usize, b_start: usize, b_end: usize) -> bool {
    a_start <= b_end && b_start <= a_end
}

fn build_code_actions_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    req_start_line: usize,
    req_start_col: usize,
    req_end_line: usize,
    req_end_col: usize,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let req_start = utf16_pos_to_byte_offset(&doc.text, req_start_line, req_start_col);
    let req_end = utf16_pos_to_byte_offset(&doc.text, req_end_line, req_end_col);

    let mut actions = Vec::new();
    let mut seen_titles = BTreeSet::new();

    // 1. Lint quick-fixes overlapping requested range
    for ld in lint_source(&doc.text) {
        if !ranges_overlap(ld.start, ld.end, req_start, req_end) {
            continue;
        }
        if let Some(fix) = ld.fix
            && seen_titles.insert(fix.title.clone())
        {
            let edits_json: Vec<String> = fix
                .edits
                .iter()
                .map(|e| {
                    let r = format_utf16_range(&doc.text, e.start, e.end);
                    format!("{{\"range\":{r},\"newText\":{}}}", json_escape(&e.new_text))
                })
                .collect();
            actions.push(format!(
                "{{\"title\":{},\"kind\":\"quickfix\",\"isPreferred\":true,\"edit\":{{\"changes\":{{{}:[{}]}}}}}}",
                json_escape(&fix.title),
                json_escape(&doc.uri),
                edits_json.join(",")
            ));
        }
    }

    // 2. Compiler-error quick-fixes (auto-import on unresolved names/modules, `$` prefix, `.len` -> `.length`)
    let tokens = lex_source(&doc.text);
    let imports = parse_imports(&doc.text, &tokens);
    let importable = index.collect_importable_modules(tc, &doc.path, extra_opts);

    for diag in &doc.last_compiler_diags {
        if !ranges_overlap(diag.start, diag.end, req_start, req_end) {
            continue;
        }
        let code_upper = diag.code.to_ascii_uppercase();
        let span_text = doc
            .text
            .get(diag.start..diag.end.min(doc.text.len()))
            .unwrap_or("")
            .trim();

        // Missing `$` prefix on common prelude constructors (`Some`, `Nothing`, `Ok`, `Err`)
        if matches!(
            code_upper.as_str(),
            "UNKNOWN_VALUE" | "UNKNOWN_NAME" | "UNKNOWN_CONSTRUCTOR"
        ) && matches!(span_text, "Some" | "Nothing" | "Ok" | "Err")
        {
            let title = format!("Prefix constructor with `$` (`${span_text}`)");
            if seen_titles.insert(title.clone()) {
                let r = format_utf16_range(&doc.text, diag.start, diag.end);
                actions.push(format!(
                    "{{\"title\":{},\"kind\":\"quickfix\",\"isPreferred\":true,\"edit\":{{\"changes\":{{{}:[{{\"range\":{r},\"newText\":{}}}]}}}}}}",
                    json_escape(&title),
                    json_escape(&doc.uri),
                    json_escape(&format!("${span_text}"))
                ));
            }
        }

        // `.len` -> `.length`
        if code_upper == "MISSING_MEMBER" && span_text == "len" {
            let title = "Replace `.len` with `.length`".to_string();
            if seen_titles.insert(title.clone()) {
                let r = format_utf16_range(&doc.text, diag.start, diag.end);
                actions.push(format!(
                    "{{\"title\":{},\"kind\":\"quickfix\",\"isPreferred\":true,\"edit\":{{\"changes\":{{{}:[{{\"range\":{r},\"newText\":\"length\"}}]}}}}}}",
                    json_escape(&title),
                    json_escape(&doc.uri)
                ));
            }
        }

        // Auto-import suggestions for unresolved symbols / module aliases
        if matches!(
            code_upper.as_str(),
            "UNKNOWN_VALUE" | "UNKNOWN_NAME" | "INFINITE_TYPE" | "UNKNOWN_EFFECT" | "UNKNOWN_CONSTRUCTOR"
        ) {
            let (word, qual) = word_at_byte(&doc.text, diag.start);
            let target_sym = if !word.is_empty() {
                word
            } else {
                span_text.trim_start_matches('$').to_string()
            };
            if target_sym.is_empty() {
                continue;
            }

            // If `alias.sym` or `alias` matches an importable module stem
            let candidate_alias = qual.as_deref().unwrap_or(target_sym.as_str());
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
                            actions.push(format!(
                                "{{\"title\":{},\"kind\":\"quickfix\",\"isPreferred\":true,\"edit\":{{\"changes\":{{{}:[{edit}]}}}}}}",
                                json_escape(&title),
                                json_escape(&doc.uri)
                            ));
                        }
                    }
                }
            }

            // If unqualified `target_sym` matches an exported symbol (or constructor's parent type)
            if qual.is_none() {
                for m in &importable {
                    for d in &m.decls {
                        if d.is_private || d.kind == "implement" || d.kind == "test" {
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
                                    actions.push(format!(
                                        "{{\"title\":{},\"kind\":\"quickfix\",\"edit\":{{\"changes\":{{{}:[{edit}]}}}}}}",
                                        json_escape(&title),
                                        json_escape(&doc.uri)
                                    ));
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    format!("[{}]", actions.join(","))
}

// ---------------------------------------------------------------------------
// Main LSP JSON-RPC Loop
// ---------------------------------------------------------------------------

pub fn run_lsp_loop<R: BufRead, W: Write>(
    tc: &Toolchain,
    extra_opts: &[String],
    reader: &mut R,
    writer: &mut W,
) -> i32 {
    let mut docs: BTreeMap<String, OpenDoc> = BTreeMap::new();
    let mut serve: Option<ServeSession> = None;
    let mut index = WorkspaceIndex::new();
    let mut shutdown = false;

    while let Ok(Some(body)) = read_lsp_message(reader) {
        let Ok(msg) = parse_json(&body) else {
            continue;
        };
        let Some(method) = msg.get("method").and_then(|v| v.as_str()) else {
            continue;
        };
        let id = msg.get("id");
        let params = msg.get("params");

        match method {
            "initialize" => {
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{{\"capabilities\":{{\"positionEncoding\":\"utf-16\",\"textDocumentSync\":{{\"openClose\":true,\"change\":1,\"save\":true}},\"hoverProvider\":true,\"definitionProvider\":true,\"documentSymbolProvider\":true,\"documentFormattingProvider\":true,\"codeActionProvider\":{{\"codeActionKinds\":[\"quickfix\"]}},\"completionProvider\":{{\"resolveProvider\":false,\"triggerCharacters\":[\".\",\"$\",\"\\\"\",\"/\"]}},\"diagnosticProvider\":{{\"interFileDependencies\":true,\"workspaceDiagnostics\":false}}}},\"serverInfo\":{{\"name\":\"squid\",\"version\":{}}}}}}}",
                    format_id(id),
                    json_escape(crate::VERSION)
                );
                if write_lsp_message(writer, &resp).is_err() {
                    return 1;
                }
            }
            "initialized" | "$/cancelRequest" => {}
            "shutdown" => {
                shutdown = true;
                if let Some(old) = serve.take() {
                    old.close();
                }
                let resp = format!("{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":null}}", format_id(id));
                let _ = write_lsp_message(writer, &resp);
            }
            "exit" => {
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
                    let mut doc = OpenDoc {
                        uri: uri.to_string(),
                        path: uri_to_path(uri),
                        text: text.to_string(),
                        version,
                        last_compiler_diags: Vec::new(),
                    };
                    let diags = diagnose_doc(tc, &mut doc, extra_opts);
                    let notif = format!(
                        "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":{},\"version\":{},\"diagnostics\":[{}]}}}}",
                        json_escape(&doc.uri),
                        doc.version,
                        diags.join(",")
                    );
                    let _ = write_lsp_message(writer, &notif);
                    docs.insert(uri.to_string(), doc);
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
                    doc.text = text.to_string();
                    if let Some(ver) = td.get("version").and_then(|v| v.as_u64()) {
                        doc.version = ver as i64;
                    }
                    let diags = diagnose_doc(tc, doc, extra_opts);
                    let notif = format!(
                        "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":{},\"version\":{},\"diagnostics\":[{}]}}}}",
                        json_escape(&doc.uri),
                        doc.version,
                        diags.join(",")
                    );
                    let _ = write_lsp_message(writer, &notif);
                }
            }
            "textDocument/didSave" => {
                if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get_mut(uri)
                {
                    let diags = diagnose_doc(tc, doc, extra_opts);
                    let notif = format!(
                        "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":{},\"version\":{},\"diagnostics\":[{}]}}}}",
                        json_escape(&doc.uri),
                        doc.version,
                        diags.join(",")
                    );
                    let _ = write_lsp_message(writer, &notif);
                }
            }
            "textDocument/didClose" => {
                if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                {
                    if let Some(closed) = docs.remove(uri)
                        && let Some(sess) = serve.as_ref()
                        && (sess.entry == closed.path
                            || fs::canonicalize(&closed.path).ok().as_deref()
                                == Some(sess.entry.as_path()))
                        && let Some(old) = serve.take()
                    {
                        old.close();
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
                    build_hover_json(tc, doc, line, col, extra_opts, &mut index)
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
                    build_code_actions_json(tc, doc, sl, sc, el, ec, extra_opts, &mut index)
                } else {
                    "[]".to_string()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{result}}}",
                    format_id(id)
                );
                let _ = write_lsp_message(writer, &resp);
            }
            "textDocument/diagnostic" => {
                let items = if let Some(uri) = params
                    .and_then(|p| p.get("textDocument"))
                    .and_then(|td| td.get("uri"))
                    .and_then(|v| v.as_str())
                    && let Some(doc) = docs.get_mut(uri)
                {
                    diagnose_doc(tc, doc, extra_opts)
                } else {
                    Vec::new()
                };
                let resp = format!(
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{{\"kind\":\"full\",\"items\":[{}]}}}}",
                    format_id(id),
                    items.join(",")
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
    let mut reader = BufReader::new(stdin.lock());
    let mut writer = stdout.lock();
    run_lsp_loop(tc, &extra_opts, &mut reader, &mut writer)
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
        let mut reader = Cursor::new(input);
        let mut output = Vec::new();
        let code = run_lsp_loop(&tc, &[], &mut reader, &mut output);
        assert_eq!(code, 0);

        let mut out_reader = Cursor::new(output);
        let m1 = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(m1.contains("\"documentFormattingProvider\":true"));
        assert!(m1.contains("\"hoverProvider\":true"));
        assert!(m1.contains("\"definitionProvider\":true"));
        assert!(m1.contains("\"documentSymbolProvider\":true"));
        assert!(m1.contains("\"codeActionProvider\""));
        let m2 = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(m2.contains("\"id\":2"));
    }

    #[test]
    fn auto_import_completions_for_stdlib_symbol_and_alias() {
        let tc = test_toolchain();
        let mut index = WorkspaceIndex::new();
        let mut serve = None;
        let tmp_path = std::env::temp_dir().join("squid_lsp_auto_import_test.sq");

        // Case 1: unqualified `split_wh` suggests `split_whitespace` with `import { split_whitespace } from "std/text"`
        let src1 = "func f (s: Text): U32 =>\n  let w = split_wh\n  return 0\n";
        let doc1 = OpenDoc {
            uri: path_to_uri(&tmp_path),
            path: tmp_path.clone(),
            text: src1.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        };
        let mut open = BTreeMap::new();
        open.insert(doc1.uri.clone(), OpenDoc {
            uri: doc1.uri.clone(),
            path: doc1.path.clone(),
            text: doc1.text.clone(),
            version: 1,
            last_compiler_diags: Vec::new(),
        });
        let comp1 = build_completion_json(&tc, &doc1, &open, 1, 18, &[], &mut serve, &mut index);
        assert!(
            comp1.contains("\"label\":\"split_whitespace\"")
                && comp1.contains("import { split_whitespace } from \\\"std/text\\\""),
            "expected auto-import for split_whitespace, got: {comp1}"
        );

        // Case 2: unimported alias `bytes.eq` suggests `equal` with `import * as bytes from "std/bytes"`
        let src2 = "func f (a: #[U8]) -> (b: #[U8]): Bool =>\n  return bytes.eq\n";
        let doc2 = OpenDoc {
            uri: path_to_uri(&tmp_path),
            path: tmp_path.clone(),
            text: src2.to_string(),
            version: 2,
            last_compiler_diags: Vec::new(),
        };
        let comp2 = build_completion_json(&tc, &doc2, &open, 1, 17, &[], &mut None, &mut index);
        assert!(
            comp2.contains("\"label\":\"equal\"")
                && comp2.contains("import * as bytes from \\\"std/bytes\\\""),
            "expected namespace auto-import for bytes.equal, got: {comp2}"
        );

        // Case 3: merges into an existing `import { length } from "std/text"`
        let src3 = "import { length } from \"std/text\"\n\nfunc f (s: Text): U32 =>\n  let w = split_wh\n  return length s\n";
        let doc3 = OpenDoc {
            uri: path_to_uri(&tmp_path),
            path: tmp_path.clone(),
            text: src3.to_string(),
            version: 3,
            last_compiler_diags: Vec::new(),
        };
        let comp3 = build_completion_json(&tc, &doc3, &open, 3, 18, &[], &mut None, &mut index);
        assert!(
            comp3.contains(", split_whitespace "),
            "expected merge into existing import, got: {comp3}"
        );

        // Case 4: import path completion inside `import * as t from "std/te"`
        let src4 = "import * as t from \"std/te\"\n";
        let doc4 = OpenDoc {
            uri: path_to_uri(&tmp_path),
            path: tmp_path,
            text: src4.to_string(),
            version: 4,
            last_compiler_diags: Vec::new(),
        };
        let comp4 = build_completion_json(&tc, &doc4, &open, 0, 26, &[], &mut None, &mut index);
        assert!(
            comp4.contains("\"label\":\"std/text\""),
            "expected std/text import path completion, got: {comp4}"
        );
    }

    #[test]
    fn lsp_publishes_lint_warnings_and_quick_fixes() {
        let tc = test_toolchain();
        let tmp_path = std::env::temp_dir().join("squid_lsp_lint_action_test.sq");
        let uri = path_to_uri(&tmp_path);
        let src = "import * as bytes from \"std/bytes\"\n\nfunc f (unused_p: U32): Bool =>\n  let flag = true\n  return flag == true\n";

        let mut input = Vec::new();
        let req_init = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}"#;
        let req_open = format!(
            "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{{\"textDocument\":{{\"uri\":{},\"languageId\":\"squid\",\"version\":1,\"text\":{}}}}}}}",
            json_escape(&uri),
            json_escape(src)
        );
        let req_action = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/codeAction\",\"params\":{{\"textDocument\":{{\"uri\":{}}},\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":4,\"character\":20}}}},\"context\":{{\"diagnostics\":[]}}}}}}",
            json_escape(&uri)
        );
        let req_syms = format!(
            "{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/documentSymbol\",\"params\":{{\"textDocument\":{{\"uri\":{}}}}}}}",
            json_escape(&uri)
        );
        let req_shut = r#"{"jsonrpc":"2.0","id":4,"method":"shutdown","params":null}"#;
        let req_exit = r#"{"jsonrpc":"2.0","method":"exit"}"#;

        for r in [req_init.to_string(), req_open, req_action, req_syms, req_shut.to_string(), req_exit.to_string()] {
            write_lsp_message(&mut input, &r).unwrap();
        }

        let mut reader = Cursor::new(input);
        let mut output = Vec::new();
        let code = run_lsp_loop(&tc, &[], &mut reader, &mut output);
        assert_eq!(code, 0);

        let mut out_reader = Cursor::new(output);
        let _init_resp = read_lsp_message(&mut out_reader).unwrap().unwrap();
        let diag_notif = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(diag_notif.contains("UNUSED_IMPORT"), "missing UNUSED_IMPORT: {diag_notif}");
        assert!(diag_notif.contains("UNUSED_PARAMETER"), "missing UNUSED_PARAMETER: {diag_notif}");
        assert!(diag_notif.contains("REDUNDANT_BOOL"), "missing REDUNDANT_BOOL: {diag_notif}");
        assert!(diag_notif.contains("\"tags\":[1]"), "missing Unnecessary tag: {diag_notif}");

        let actions_resp = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(actions_resp.contains("Remove unused import `bytes`"), "missing import fix: {actions_resp}");
        assert!(actions_resp.contains("Prefix `unused_p` with `_`"), "missing param fix: {actions_resp}");
        assert!(actions_resp.contains("Simplify to `flag`"), "missing bool fix: {actions_resp}");

        let syms_resp = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(syms_resp.contains("\"name\":\"f\""), "missing symbol f: {syms_resp}");
    }

    #[test]
    fn lsp_definition_and_native_serve_completion() {
        let tc = test_toolchain();
        if tc.squidc.is_none() {
            return;
        }
        let tmp_path = std::env::temp_dir().join("squid_lsp_native_complete_test.sq");
        let src = "import * as text from \"std/text\"\n\nfunc main (s: Text): U32 =>\n  let local_count = text.length s\n  return local_\n";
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
        open.insert(uri.clone(), OpenDoc {
            uri,
            path: tmp_path.clone(),
            text: src.to_string(),
            version: 1,
            last_compiler_diags: Vec::new(),
        });

        let mut serve = None;
        let mut index = WorkspaceIndex::new();

        // Native type-aware completion should suggest local variable `local_count` with type `U32`!
        let comp = build_completion_json(&tc, &doc, &open, 4, 15, &[], &mut serve, &mut index);
        assert!(
            comp.contains("\"label\":\"local_count\""),
            "expected native local variable completion `local_count`, got: {comp}"
        );

        // Go-to-definition on `text.length` jumps into `std/text.sq`!
        let def = build_definition_json(&tc, &doc, 3, 27, &[], &mut index);
        assert!(
            def.contains("std/text.sq"),
            "expected go-to-definition into std/text.sq, got: {def}"
        );

        if let Some(s) = serve.take() {
            s.close();
        }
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
        assert!(
            diags.iter().any(|d| d.contains("\"severity\":1")),
            "expected compiler error for unimported `bytes`, got: {diags:?}"
        );
        let mut index = WorkspaceIndex::new();
        let actions = build_code_actions_json(&tc, &doc, 1, 9, 1, 20, &[], &mut index);
        assert!(
            actions.contains("import * as bytes from \\\"std/bytes\\\""),
            "expected auto-import quick fix for std/bytes, got: {actions}"
        );
    }
}
