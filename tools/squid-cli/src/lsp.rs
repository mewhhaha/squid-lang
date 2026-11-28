#![forbid(unsafe_code)]

use crate::diag::{JsonValue, json_escape, parse_compiler_diagnostics, parse_json};
use crate::doc::{DocModule, query_doc_modules};
use crate::fmt::format_source;
use crate::{Toolchain, fill_project_defaults, run_squidc};
use std::collections::BTreeMap;
use std::fs;
use std::io::{self, BufRead, BufReader, Write};
use std::path::{Path, PathBuf};

const KEYWORDS: &[&str] = &[
    "func", "const", "let", "io", "type", "is", "data", "effect", "contract", "opaque", "import",
    "from", "as", "private", "own", "return", "if", "then", "else", "case", "of", "for", "in",
    "ever", "break", "continue", "use", "handler", "true", "false", "and", "or", "not", "self",
    "where", "implement",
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
    // Check for `prefix.word` qualification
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
    write!(writer, "Content-Length: {}\r\n\r\n{}", json_body.len(), json_body)?;
    writer.flush()
}

fn format_id(id: Option<&JsonValue>) -> String {
    match id {
        Some(JsonValue::Number(n)) => format!("{}", *n as i64),
        Some(JsonValue::Str(s)) => json_escape(s),
        _ => "null".to_string(),
    }
}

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
    let target = if use_tmp { tmp.as_path() } else { doc.path.as_path() };
    let res = f(target);
    if use_tmp {
        let _ = fs::remove_file(&tmp);
    }
    res
}

fn diagnose_doc(tc: &Toolchain, doc: &OpenDoc, extra_opts: &[String]) -> Vec<String> {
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
        let diags = parse_compiler_diagnostics(&res.stdout);
        let mut out = Vec::new();
        for d in diags {
            if d.code == "no_entry" || d.message.contains("exports nothing") {
                continue;
            }
            if !d.filename.is_empty() && d.filename != target_str.as_ref() && d.filename != doc.path.to_string_lossy() {
                continue;
            }
            let (sl, sc) = byte_offset_to_utf16_pos(&doc.text, d.start as usize);
            let end_byte = (d.end as usize).max(d.start as usize);
            let (el, ec) = byte_offset_to_utf16_pos(&doc.text, end_byte);
            let code_upper = d.code.to_ascii_uppercase();
            out.push(format!(
                "{{\"range\":{{\"start\":{{\"line\":{sl},\"character\":{sc}}},\"end\":{{\"line\":{el},\"character\":{ec}}}}},\"severity\":1,\"code\":{},\"source\":\"squid\",\"message\":{}}}",
                json_escape(&code_upper),
                json_escape(&d.message)
            ));
        }
        out
    })
}

fn doc_modules_for(tc: &Toolchain, doc: &OpenDoc, extra_opts: &[String]) -> Vec<DocModule> {
    with_temp_overlay(doc, |target| {
        query_doc_modules(tc, target, true, extra_opts)
            .map(|(m, _)| m)
            .unwrap_or_default()
    })
}

fn build_hover_json(tc: &Toolchain, doc: &OpenDoc, line: usize, col: usize, extra_opts: &[String]) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, _qual) = word_at_byte(&doc.text, off);
    if word.is_empty() {
        return "null".to_string();
    }
    let modules = doc_modules_for(tc, doc, extra_opts);
    for m in &modules {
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

fn build_completion_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    line: usize,
    col: usize,
    extra_opts: &[String],
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (prefix, qualifier) = word_at_byte(&doc.text, off);
    let is_ctor_trigger = off > 0 && doc.text.as_bytes().get(off.saturating_sub(1)) == Some(&b'$');
    let mut items = Vec::new();
    let mut seen = BTreeMap::new();

    let modules = doc_modules_for(tc, doc, extra_opts);
    for m in &modules {
        // When qualified with `alias.`, prefer modules matching the alias stem.
        if let Some(q) = &qualifier {
            let stem = Path::new(&m.filename)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("");
            if !stem.eq_ignore_ascii_case(q) && !m.display_name.contains(q.as_str()) {
                continue;
            }
        }
        for item in &m.items {
            if !prefix.is_empty() && !item.name.starts_with(prefix.as_str()) {
                continue;
            }
            if is_ctor_trigger && item.kind != "type" {
                continue;
            }
            if seen.insert(item.name.clone(), ()).is_none() {
                let kind_num = match item.kind.as_str() {
                    "func" => 3,
                    "const" => 21,
                    "type" => 22,
                    "effect" | "contract" => 8,
                    _ => 6,
                };
                items.push(format!(
                    "{{\"label\":{},\"kind\":{kind_num},\"detail\":{}}}",
                    json_escape(&item.name),
                    json_escape(&item.signature)
                ));
            }
        }
    }

    if qualifier.is_none() && !is_ctor_trigger {
        for kw in KEYWORDS {
            if (prefix.is_empty() || kw.starts_with(prefix.as_str()))
                && seen.insert((*kw).to_string(), ()).is_none()
            {
                items.push(format!("{{\"label\":{},\"kind\":14}}", json_escape(kw)));
            }
        }
        for ty in BUILTIN_TYPES {
            if (prefix.is_empty() || ty.starts_with(prefix.as_str()))
                && seen.insert((*ty).to_string(), ()).is_none()
            {
                items.push(format!("{{\"label\":{},\"kind\":22}}", json_escape(ty)));
            }
        }
    }

    format!("{{\"isIncomplete\":false,\"items\":[{}]}}", items.join(","))
}

pub fn run_lsp_loop<R: BufRead, W: Write>(
    tc: &Toolchain,
    extra_opts: &[String],
    reader: &mut R,
    writer: &mut W,
) -> i32 {
    let mut docs: BTreeMap<String, OpenDoc> = BTreeMap::new();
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
                    "{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":{{\"capabilities\":{{\"positionEncoding\":\"utf-16\",\"textDocumentSync\":{{\"openClose\":true,\"change\":1,\"save\":true}},\"hoverProvider\":true,\"documentFormattingProvider\":true,\"completionProvider\":{{\"resolveProvider\":false,\"triggerCharacters\":[\".\",\"$\"]}},\"diagnosticProvider\":{{\"interFileDependencies\":true,\"workspaceDiagnostics\":false}}}},\"serverInfo\":{{\"name\":\"squid\",\"version\":{}}}}}}}",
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
                let resp = format!("{{\"jsonrpc\":\"2.0\",\"id\":{},\"result\":null}}", format_id(id));
                let _ = write_lsp_message(writer, &resp);
            }
            "exit" => {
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
                    };
                    let diags = diagnose_doc(tc, &doc, extra_opts);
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
                    && let Some(doc) = docs.get(uri)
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
                    docs.remove(uri);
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
                        let (end_line, end_col) = byte_offset_to_utf16_pos(&doc.text, doc.text.len());
                        format!(
                            "[{{\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":{end_line},\"character\":{end_col}}}}},\"newText\":{}}}]",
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
                    build_hover_json(tc, doc, line, col, extra_opts)
                } else {
                    "null".to_string()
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
                    build_completion_json(tc, doc, line, col, extra_opts)
                } else {
                    "{\"isIncomplete\":false,\"items\":[]}".to_string()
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
                    && let Some(doc) = docs.get(uri)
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
                     Run the native zero-Deno Squid Language Server over stdio (JSON-RPC 2.0)."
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
    use super::{
        byte_offset_to_utf16_pos, read_lsp_message, run_lsp_loop, utf16_pos_to_byte_offset,
        word_at_byte, write_lsp_message,
    };
    use crate::Toolchain;
    use std::io::Cursor;
    use std::path::PathBuf;

    #[test]
    fn utf16_and_word_helpers() {
        let s = "let x = bytes.equal a b\n🚀ok";
        let off = s.find("equal").unwrap() + 2;
        assert_eq!(word_at_byte(s, off), ("equal".to_string(), Some("bytes".to_string())));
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
        let m2 = read_lsp_message(&mut out_reader).unwrap().unwrap();
        assert!(m2.contains("\"id\":2"));
    }
}
