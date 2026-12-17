#![forbid(unsafe_code)]

use crate::diag::{byte_to_line_col, json_escape};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LintSeverity {
    Warning,
    Hint,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LintTag {
    Unnecessary,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LintEdit {
    pub start: usize,
    pub end: usize,
    pub new_text: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LintFix {
    pub title: String,
    pub edits: Vec<LintEdit>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LintDiagnostic {
    pub code: &'static str,
    pub severity: LintSeverity,
    pub tag: Option<LintTag>,
    pub start: usize,
    pub end: usize,
    pub message: String,
    pub fix: Option<LintFix>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TokKind {
    Ident,
    Number,
    StringLit,
    CharLit,
    Symbol,
    Newline,
}

#[derive(Clone, Debug)]
pub struct Tok {
    pub kind: TokKind,
    pub start: usize,
    pub end: usize,
    pub text: String,
    pub indent: usize,
}

#[derive(Clone, Debug)]
pub struct ImportBinding {
    pub original_name: String,
    pub local_name: String,
    pub local_start: usize,
    pub local_end: usize,
    pub item_start: usize,
    pub item_end: usize,
}

#[derive(Clone, Debug)]
pub enum ImportKind {
    Namespace {
        alias: String,
    },
    Named {
        bindings: Vec<ImportBinding>,
        open_brace: usize,
        close_brace: usize,
    },
}

#[derive(Clone, Debug)]
pub struct ParsedImport {
    pub full_start: usize,
    pub full_end: usize,
    pub line_end: usize,
    pub path: String,
    pub path_start: usize,
    pub path_end: usize,
    pub kind: ImportKind,
}

#[derive(Clone, Debug)]
pub struct ConstructorDecl {
    pub name: String,
    pub start: usize,
    pub end: usize,
}

#[derive(Clone, Debug)]
pub struct ParsedDecl {
    pub kind: String, // "func", "const", "let", "type", "effect", "contract", "test"
    pub name: String,
    pub is_pub: bool,
    pub is_implement: bool,
    pub name_start: usize,
    pub name_end: usize,
    pub decl_start: usize,
    pub decl_end: usize,
    pub signature: String,
    pub doc: String,
    pub constructors: Vec<ConstructorDecl>,
}

fn is_ident_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_'
}

fn is_ident_continue(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn scan_template_string_end(bytes: &[u8], start: usize, depth: u32) -> usize {
    let n = bytes.len();
    let mut i = start + 2;
    let mut brace_depth = 0u32;
    while i < n && bytes[i] != b'\n' {
        let ch = bytes[i];
        if brace_depth == 0 {
            if ch == b'\\' && i + 1 < n && bytes[i + 1] != b'\n' {
                i += 2;
            } else if matches!(ch, b'{' | b'}') && i + 1 < n && bytes[i + 1] == ch {
                i += 2;
            } else if ch == b'{' {
                brace_depth = 1;
                i += 1;
            } else if ch == b'"' {
                return i + 1;
            } else {
                i += 1;
            }
        } else if ch == b'{' {
            brace_depth += 1;
            i += 1;
        } else if ch == b'}' {
            brace_depth -= 1;
            i += 1;
        } else if ch == b'$' && i + 1 < n && bytes[i + 1] == b'"' && depth < 32 {
            i = scan_template_string_end(bytes, i, depth + 1);
        } else if ch == b'"' {
            i += 1;
            while i < n && bytes[i] != b'\n' {
                if bytes[i] == b'\\' && i + 1 < n && bytes[i + 1] != b'\n' {
                    i += 2;
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
        } else if ch == b'\'' {
            i += 1;
            while i < n && bytes[i] != b'\n' {
                if bytes[i] == b'\\' && i + 1 < n && bytes[i + 1] != b'\n' {
                    i += 2;
                } else if bytes[i] == b'\'' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
        } else {
            i += 1;
        }
    }
    i
}

pub(crate) fn template_interp_ranges(text: &str) -> Vec<(usize, usize)> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    if bytes.len() < 3 || bytes[0] != b'$' || bytes[1] != b'"' {
        return out;
    }
    let end = if bytes[bytes.len() - 1] == b'"' {
        bytes.len() - 1
    } else {
        bytes.len()
    };
    let mut i = 2usize;
    while i < end {
        let ch = bytes[i];
        if ch == b'\\' && i + 1 < end {
            i += 2;
        } else if matches!(ch, b'{' | b'}') && i + 1 < end && bytes[i + 1] == ch {
            i += 2;
        } else if ch == b'{' {
            let expr_start = i + 1;
            i += 1;
            let mut depth = 1u32;
            while i < end && depth > 0 {
                let c = bytes[i];
                if c == b'{' {
                    depth += 1;
                    i += 1;
                } else if c == b'}' {
                    depth -= 1;
                    if depth == 0 {
                        out.push((expr_start, i));
                        i += 1;
                        break;
                    }
                    i += 1;
                } else if c == b'$' && i + 1 < end && bytes[i + 1] == b'"' {
                    i = scan_template_string_end(bytes, i, 0).min(end);
                } else if c == b'"' {
                    i += 1;
                    while i < end {
                        if bytes[i] == b'\\' && i + 1 < end {
                            i += 2;
                        } else if bytes[i] == b'"' {
                            i += 1;
                            break;
                        } else {
                            i += 1;
                        }
                    }
                } else if c == b'\'' {
                    i += 1;
                    while i < end {
                        if bytes[i] == b'\\' && i + 1 < end {
                            i += 2;
                        } else if bytes[i] == b'\'' {
                            i += 1;
                            break;
                        } else {
                            i += 1;
                        }
                    }
                } else {
                    i += 1;
                }
            }
        } else {
            i += 1;
        }
    }
    out
}

pub fn lex_source(source: &str) -> Vec<Tok> {
    let bytes = source.as_bytes();
    let n = bytes.len();
    let mut i = 0usize;
    let mut at_line_start = true;
    let mut cur_indent = 0usize;
    let mut out = Vec::new();

    while i < n {
        let b = bytes[i];
        if b == b'\n' {
            out.push(Tok {
                kind: TokKind::Newline,
                start: i,
                end: i + 1,
                text: "\n".to_string(),
                indent: cur_indent,
            });
            i += 1;
            at_line_start = true;
            cur_indent = 0;
            continue;
        }
        if b == b'\r' {
            i += 1;
            continue;
        }
        if b == b' ' || b == b'\t' {
            if at_line_start {
                cur_indent += if b == b'\t' { 2 } else { 1 };
            }
            i += 1;
            continue;
        }
        // Line comment
        if b == b'/' && i + 1 < n && bytes[i + 1] == b'/' {
            while i < n && bytes[i] != b'\n' {
                i += 1;
            }
            continue;
        }
        at_line_start = false;

        // Byte strings keep their prefix.
        if b == b'b' && i + 1 < n && bytes[i + 1] == b'"' {
            let start = i;
            i += 2;
            while i < n && bytes[i] != b'\n' {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Tok {
                kind: TokKind::StringLit,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // Template strings ($"...") keep their prefix and track nested braces/quotes.
        if b == b'$' && i + 1 < n && bytes[i + 1] == b'"' {
            let start = i;
            i = scan_template_string_end(bytes, start, 0);
            out.push(Tok {
                kind: TokKind::StringLit,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // String literal "..."
        if b == b'"' {
            let start = i;
            i += 1;
            while i < n && bytes[i] != b'\n' {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Tok {
                kind: TokKind::StringLit,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // Char literal '...'
        if b == b'\'' {
            let start = i;
            i += 1;
            while i < n && bytes[i] != b'\n' {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'\'' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Tok {
                kind: TokKind::CharLit,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // Number literal
        if b.is_ascii_digit() {
            let start = i;
            i += 1;
            if b == b'0' && i < n && matches!(bytes[i], b'x' | b'X' | b'b' | b'B' | b'o' | b'O') {
                i += 1;
                while i < n && (bytes[i].is_ascii_hexdigit() || bytes[i] == b'_') {
                    i += 1;
                }
            } else {
                while i < n && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
                    i += 1;
                }
                if i + 1 < n && bytes[i] == b'.' && bytes[i + 1].is_ascii_digit() {
                    i += 1;
                    while i < n && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
                        i += 1;
                    }
                }
                if i < n && matches!(bytes[i], b'e' | b'E') {
                    let save = i;
                    i += 1;
                    if i < n && matches!(bytes[i], b'+' | b'-') {
                        i += 1;
                    }
                    if i < n && bytes[i].is_ascii_digit() {
                        while i < n && (bytes[i].is_ascii_digit() || bytes[i] == b'_') {
                            i += 1;
                        }
                    } else {
                        i = save;
                    }
                }
            }
            if i < n && matches!(bytes[i], b'u' | b'i' | b'f') {
                let save = i;
                i += 1;
                while i < n && bytes[i].is_ascii_digit() {
                    i += 1;
                }
                if i == save + 1 {
                    i = save;
                }
            }
            out.push(Tok {
                kind: TokKind::Number,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // Identifier
        if is_ident_start(b) {
            let start = i;
            i += 1;
            while i < n && is_ident_continue(bytes[i]) {
                i += 1;
            }
            out.push(Tok {
                kind: TokKind::Ident,
                start,
                end: i,
                text: source[start..i].to_string(),
                indent: cur_indent,
            });
            continue;
        }
        // Multi-char symbols
        let start = i;
        let sym_len = if bytes[i..].starts_with(b"...")
            || bytes[i..].starts_with(b"..=")
            || bytes[i..].starts_with(b"..<")
            || bytes[i..].starts_with(b"<$>")
        {
            3
        } else if i + 1 < n
            && matches!(
                &bytes[i..i + 2],
                b":="
                    | b"=>"
                    | b"->"
                    | b"<-"
                    | b"<~"
                    | b".."
                    | b"=="
                    | b"!="
                    | b"<="
                    | b">="
                    | b"<<"
                    | b">>"
                    | b"**"
                    | b"|>"
                    | b"<|"
                    | b"#["
                    | b"%["
                    | b"~["
                    | b"&["
                    | b"@["
            )
        {
            2
        } else {
            // Advance by one full UTF-8 character
            let ch = source[i..].chars().next().unwrap_or(' ');
            ch.len_utf8()
        };
        i += sym_len;
        out.push(Tok {
            kind: TokKind::Symbol,
            start,
            end: i,
            text: source[start..i].to_string(),
            indent: cur_indent,
        });
    }
    out
}

fn line_end_after(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = pos.min(bytes.len());
    while i < bytes.len() && bytes[i] != b'\n' {
        i += 1;
    }
    if i < bytes.len() && bytes[i] == b'\n' {
        i += 1;
    }
    i
}

pub fn parse_imports(source: &str, tokens: &[Tok]) -> Vec<ParsedImport> {
    let mut imports = Vec::new();
    let n = tokens.len();
    let mut i = 0usize;

    while i < n {
        if tokens[i].kind == TokKind::Newline {
            i += 1;
            continue;
        }
        if tokens[i].indent != 0 {
            break;
        }
        if tokens[i].kind != TokKind::Ident || tokens[i].text != "import" {
            break;
        }
        let full_start = tokens[i].start;
        i += 1;
        while i < n && tokens[i].kind == TokKind::Newline {
            i += 1;
        }
        if i >= n {
            break;
        }
        let kind = if tokens[i].kind == TokKind::Symbol && tokens[i].text == "*" {
            i += 1;
            if i < n && tokens[i].kind == TokKind::Ident && tokens[i].text == "as" {
                i += 1;
            }
            if i < n && tokens[i].kind == TokKind::Ident {
                let alias = tokens[i].text.clone();
                i += 1;
                ImportKind::Namespace { alias }
            } else {
                while i < n && tokens[i].kind != TokKind::Newline {
                    i += 1;
                }
                continue;
            }
        } else if tokens[i].kind == TokKind::Symbol && tokens[i].text == "{" {
            let open_brace = tokens[i].start;
            i += 1;
            let mut bindings = Vec::new();
            let mut close_brace = open_brace;
            while i < n {
                if tokens[i].kind == TokKind::Newline {
                    i += 1;
                    continue;
                }
                if tokens[i].kind == TokKind::Symbol && tokens[i].text == "}" {
                    close_brace = tokens[i].start;
                    i += 1;
                    break;
                }
                let item_start = tokens[i].start;
                // Operator name like `(++)` or regular identifier
                let (orig, orig_start, orig_end) =
                    if tokens[i].kind == TokKind::Symbol && tokens[i].text == "(" {
                        let op_start = tokens[i].start;
                        i += 1;
                        let mut op = String::new();
                        while i < n
                            && !(tokens[i].kind == TokKind::Symbol && tokens[i].text == ")")
                        {
                            op.push_str(&tokens[i].text);
                            i += 1;
                        }
                        let op_end = if i < n {
                            let e = tokens[i].end;
                            i += 1;
                            e
                        } else {
                            op_start + 1
                        };
                        (format!("({op})"), op_start, op_end)
                    } else if tokens[i].kind == TokKind::Ident {
                        let name = tokens[i].text.clone();
                        let s = tokens[i].start;
                        let e = tokens[i].end;
                        i += 1;
                        (name, s, e)
                    } else {
                        i += 1;
                        continue;
                    };
                let (local_name, local_start, local_end, item_end) =
                    if i < n && tokens[i].kind == TokKind::Ident && tokens[i].text == "as" {
                        i += 1;
                        if i < n && tokens[i].kind == TokKind::Symbol && tokens[i].text == "(" {
                            let op_start = tokens[i].start;
                            i += 1;
                            let mut op = String::new();
                            while i < n
                                && !(tokens[i].kind == TokKind::Symbol && tokens[i].text == ")")
                            {
                                op.push_str(&tokens[i].text);
                                i += 1;
                            }
                            let op_end = if i < n {
                                let e = tokens[i].end;
                                i += 1;
                                e
                            } else {
                                op_start + 1
                            };
                            (format!("({op})"), op_start, op_end, op_end)
                        } else if i < n && tokens[i].kind == TokKind::Ident {
                            let lname = tokens[i].text.clone();
                            let ls = tokens[i].start;
                            let le = tokens[i].end;
                            i += 1;
                            (lname, ls, le, le)
                        } else {
                            (orig.clone(), orig_start, orig_end, orig_end)
                        }
                    } else {
                        (orig.clone(), orig_start, orig_end, orig_end)
                    };
                bindings.push(ImportBinding {
                    original_name: orig,
                    local_name,
                    local_start,
                    local_end,
                    item_start,
                    item_end,
                });
                if i < n && tokens[i].kind == TokKind::Symbol && tokens[i].text == "," {
                    i += 1;
                }
            }
            ImportKind::Named {
                bindings,
                open_brace,
                close_brace,
            }
        } else {
            while i < n && tokens[i].kind != TokKind::Newline {
                i += 1;
            }
            continue;
        };

        while i < n && tokens[i].kind == TokKind::Newline {
            i += 1;
        }
        if i < n && tokens[i].kind == TokKind::Ident && tokens[i].text == "from" {
            i += 1;
        }
        if i < n && tokens[i].kind == TokKind::StringLit {
            let raw = &tokens[i].text;
            let path = raw
                .strip_prefix('"')
                .and_then(|s| s.strip_suffix('"'))
                .unwrap_or(raw)
                .to_string();
            let path_start = tokens[i].start;
            let path_end = tokens[i].end;
            let full_end = tokens[i].end;
            let line_end = line_end_after(source, full_end);
            i += 1;
            imports.push(ParsedImport {
                full_start,
                full_end,
                line_end,
                path,
                path_start,
                path_end,
                kind,
            });
        }
    }
    imports
}

/// Compute the byte offset where a new `import ...` line should be inserted
/// (guaranteed to be after leading `//!` doc comments and existing imports,
/// and before the first declaration).
pub fn import_insert_offset(source: &str, imports: &[ParsedImport]) -> (usize, bool) {
    if let Some(last) = imports.last() {
        return (last.line_end, false);
    }
    let mut offset = 0usize;
    let mut saw_module_doc = false;
    for line in source.split_inclusive('\n') {
        let trimmed = line.trim();
        if trimmed.starts_with("//!") {
            saw_module_doc = true;
            offset += line.len();
        } else if trimmed.is_empty() && saw_module_doc {
            offset += line.len();
            break;
        } else if trimmed.is_empty() && !saw_module_doc {
            offset += line.len();
        } else {
            break;
        }
    }
    (offset, !source[offset..].trim().is_empty())
}

pub fn parse_declarations(source: &str, tokens: &[Tok]) -> Vec<ParsedDecl> {
    let mut decls: Vec<ParsedDecl> = Vec::new();
    let n = tokens.len();
    let mut i = 0usize;

    while i < n {
        if tokens[i].kind == TokKind::Newline {
            i += 1;
            continue;
        }
        if tokens[i].indent != 0 {
            while i < n && tokens[i].kind != TokKind::Newline {
                i += 1;
            }
            continue;
        }

        let decl_start = tokens[i].start;
        let mut is_pub = false;
        while i < n {
            if tokens[i].kind == TokKind::Ident && tokens[i].text == "pub" {
                is_pub = true;
                i += 1;
            } else if tokens[i].kind == TokKind::Symbol && tokens[i].text == "@[" {
                let mut depth = 1;
                i += 1;
                while i < n && depth > 0 {
                    if tokens[i].kind == TokKind::Symbol {
                        if tokens[i].text.ends_with('[') {
                            depth += 1;
                        } else if tokens[i].text == "]" {
                            depth -= 1;
                        }
                    }
                    i += 1;
                }
                while i < n && tokens[i].kind == TokKind::Newline {
                    i += 1;
                }
            } else {
                break;
            }
        }
        if i == n {
            break;
        }

        // Skip imports.
        if tokens[i].kind == TokKind::Ident && tokens[i].text == "import" {
            while i < n && tokens[i].kind != TokKind::Newline {
                i += 1;
            }
            continue;
        }

        let mut is_implement = false;
        if i < n && tokens[i].kind == TokKind::Ident && tokens[i].text == "opaque" {
            i += 1;
        }
        if i < n && tokens[i].kind == TokKind::Symbol && tokens[i].text == "#" {
            if i + 1 < n
                && tokens[i + 1].kind == TokKind::Ident
                && matches!(tokens[i + 1].text.as_str(), "kernel" | "process")
            {
                i += 2;
            }
        }
        if i < n && tokens[i].kind == TokKind::Ident && tokens[i].text == "io" {
            // `io main (...)` or `io func main (...)` or `io const ...`
            if i + 1 < n
                && tokens[i + 1].kind == TokKind::Ident
                && matches!(tokens[i + 1].text.as_str(), "func" | "const" | "let")
            {
                i += 1;
            }
        }

        if i >= n {
            break;
        }

        let kw = tokens[i].text.as_str();
        let (kind, name, name_start, name_end) = if tokens[i].kind == TokKind::Ident
            && matches!(kw, "func" | "const" | "let" | "io")
        {
            let kind_str = if kw == "io" { "func" } else { kw };
            i += 1;
            if i >= n {
                break;
            }
            if tokens[i].kind == TokKind::Symbol && tokens[i].text == "(" {
                // Operator function `func (+*) ...`
                let ns = tokens[i].start;
                i += 1;
                let mut op = String::new();
                while i < n && !(tokens[i].kind == TokKind::Symbol && tokens[i].text == ")") {
                    op.push_str(&tokens[i].text);
                    i += 1;
                }
                let ne = if i < n {
                    let e = tokens[i].end;
                    i += 1;
                    e
                } else {
                    ns + 1
                };
                (kind_str.to_string(), format!("({op})"), ns, ne)
            } else if tokens[i].kind == TokKind::Ident {
                let ns = tokens[i].start;
                let mut nm = tokens[i].text.clone();
                let mut ne = tokens[i].end;
                i += 1;
                // Associated function `func Type.method`
                if i + 1 < n
                    && tokens[i].kind == TokKind::Symbol
                    && tokens[i].text == "."
                    && tokens[i + 1].kind == TokKind::Ident
                {
                    nm.push('.');
                    nm.push_str(&tokens[i + 1].text);
                    ne = tokens[i + 1].end;
                    i += 2;
                }
                (kind_str.to_string(), nm, ns, ne)
            } else {
                while i < n && tokens[i].kind != TokKind::Newline {
                    i += 1;
                }
                continue;
            }
        } else if tokens[i].kind == TokKind::Ident && kw == "type" {
            i += 1;
            if i < n && tokens[i].kind == TokKind::Ident {
                let nm = tokens[i].text.clone();
                let ns = tokens[i].start;
                let ne = tokens[i].end;
                i += 1;
                // Look ahead on the same line for `is effect` / `is contract` / `is data`
                let mut kind_str = "type".to_string();
                let mut scan = i;
                while scan < n && tokens[scan].kind != TokKind::Newline {
                    if tokens[scan].kind == TokKind::Ident
                        && tokens[scan].text == "is"
                        && scan + 1 < n
                        && tokens[scan + 1].kind == TokKind::Ident
                    {
                        match tokens[scan + 1].text.as_str() {
                            "effect" => kind_str = "effect".to_string(),
                            "contract" => kind_str = "contract".to_string(),
                            _ => {}
                        }
                        break;
                    }
                    scan += 1;
                }
                (kind_str, nm, ns, ne)
            } else {
                while i < n && tokens[i].kind != TokKind::Newline {
                    i += 1;
                }
                continue;
            }
        } else if tokens[i].kind == TokKind::Ident && kw == "implement" {
            is_implement = true;
            let ns = tokens[i].start;
            let ne = tokens[i].end;
            i += 1;
            ("implement".to_string(), "implement".to_string(), ns, ne)
        } else if tokens[i].kind == TokKind::Ident && kw == "test" {
            let ns = tokens[i].start;
            i += 1;
            let (nm, ne) = if i < n && tokens[i].kind == TokKind::StringLit {
                let s = tokens[i]
                    .text
                    .strip_prefix('"')
                    .and_then(|t| t.strip_suffix('"'))
                    .unwrap_or(&tokens[i].text)
                    .to_string();
                let e = tokens[i].end;
                i += 1;
                (s, e)
            } else {
                ("test".to_string(), ns + 4)
            };
            ("test".to_string(), nm, ns, ne)
        } else {
            while i < n && tokens[i].kind != TokKind::Newline {
                i += 1;
            }
            continue;
        };

        // Close previous decl_end before pushing new decl
        if let Some(prev) = decls.last_mut() {
            prev.decl_end = decl_start;
        }

        // Capture header line as signature
        let sig_line_end = line_end_after(source, name_end);
        let signature = source[decl_start..sig_line_end]
            .trim()
            .trim_end_matches("=>")
            .trim()
            .to_string();
        let doc = crate::doc::extract_item_doc(source, decl_start);

        decls.push(ParsedDecl {
            kind,
            name,
            is_pub,
            is_implement,
            name_start,
            name_end,
            decl_start,
            decl_end: source.len(),
            signature,
            doc,
            constructors: Vec::new(),
        });

        while i < n && tokens[i].kind != TokKind::Newline {
            i += 1;
        }
    }

    // Extract `$Constructor` declarations for `type ... is data` declarations
    for decl in &mut decls {
        if decl.kind != "type" {
            continue;
        }
        let mut idx = 0usize;
        while idx < tokens.len() && tokens[idx].start < decl.decl_start {
            idx += 1;
        }
        let mut after_eq = false;
        let mut brace_depth = 0usize;
        while idx < tokens.len() && tokens[idx].start < decl.decl_end {
            let tok = &tokens[idx];
            if tok.kind == TokKind::Symbol {
                match tok.text.as_str() {
                    "=" if brace_depth == 0 => after_eq = true,
                    "{" => brace_depth += 1,
                    "}" => brace_depth = brace_depth.saturating_sub(1),
                    "$" if after_eq && brace_depth == 0 => {
                        if idx + 1 < tokens.len()
                            && tokens[idx + 1].kind == TokKind::Ident
                            && tokens[idx + 1].start == tok.end
                        {
                            let cname = tokens[idx + 1].text.clone();
                            let cstart = tok.start;
                            let cend = tokens[idx + 1].end;
                            if !decl.constructors.iter().any(|c| c.name == cname) {
                                decl.constructors.push(ConstructorDecl {
                                    name: cname,
                                    start: cstart,
                                    end: cend,
                                });
                            }
                        }
                    }
                    _ => {}
                }
            }
            idx += 1;
        }
    }

    decls
}

/// Remove a single unused binding from `import { a, b, c } from "..."` cleanly.
fn build_remove_import_binding_fix(
    source: &str,
    imp: &ParsedImport,
    binding_idx: usize,
) -> Option<LintFix> {
    let ImportKind::Named {
        bindings,
        open_brace,
        close_brace,
    } = &imp.kind
    else {
        return None;
    };
    if bindings.len() == 1 {
        return Some(LintFix {
            title: format!("Remove unused import `{}`", bindings[0].local_name),
            edits: vec![LintEdit {
                start: imp.full_start,
                end: imp.line_end,
                new_text: String::new(),
            }],
        });
    }
    let target = &bindings[binding_idx];
    let remaining: Vec<&str> = bindings
        .iter()
        .enumerate()
        .filter(|(idx, _)| *idx != binding_idx)
        .map(|(_, b)| source[b.item_start..b.item_end].trim())
        .collect();
    let replacement = format!("{{ {} }}", remaining.join(", "));
    Some(LintFix {
        title: format!("Remove unused import `{}`", target.local_name),
        edits: vec![LintEdit {
            start: *open_brace,
            end: close_brace + 1,
            new_text: replacement,
        }],
    })
}

fn lint_imports(
    source: &str,
    tokens: &[Tok],
    imports: &[ParsedImport],
    out: &mut Vec<LintDiagnostic>,
) {
    if imports.is_empty() {
        return;
    }
    let body_start = imports.last().map(|im| im.full_end).unwrap_or(0);

    // Collect referenced identifiers and qualified prefixes outside import statements.
    let mut used_idents: BTreeSet<&str> = BTreeSet::new();
    let mut used_namespace_prefixes: BTreeSet<&str> = BTreeSet::new();
    let mut used_ops: BTreeSet<String> = BTreeSet::new();

    for (idx, tok) in tokens.iter().enumerate() {
        if tok.start < body_start {
            continue;
        }
        if tok.kind == TokKind::Ident {
            let prev = if idx > 0 { Some(&tokens[idx - 1]) } else { None };
            let next = tokens.get(idx + 1);
            let prev_is_dot = prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == ".");
            if prev_is_dot {
                continue;
            }
            // Skip record field key `{ name: val }` or `, name: val`
            let is_record_field_key = prev
                .is_some_and(|p| p.kind == TokKind::Symbol && matches!(p.text.as_str(), "{" | ","))
                && next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ":");
            if is_record_field_key {
                continue;
            }
            // Skip declaration name (`func foo`, `const foo`, `type Foo`)
            let is_decl_name = prev.is_some_and(|p| {
                p.kind == TokKind::Ident && matches!(p.text.as_str(), "func" | "const" | "type")
            });
            if is_decl_name {
                continue;
            }
            // Skip local `let foo = ...` / `let foo: T = ...` or parameter `(foo: T)` binding site
            let is_local_binder = (prev
                .is_some_and(|p| p.kind == TokKind::Ident && p.text == "let")
                && next.is_some_and(|n| {
                    n.kind == TokKind::Symbol && matches!(n.text.as_str(), "=" | ":")
                }))
                || (prev.is_some_and(|p| p.kind == TokKind::Symbol && p.text == "(")
                    && next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ":"));
            if is_local_binder {
                continue;
            }
            let next_is_dot = next.is_some_and(|n| n.kind == TokKind::Symbol && n.text == ".");
            used_idents.insert(tok.text.as_str());
            if next_is_dot {
                used_namespace_prefixes.insert(tok.text.as_str());
            }
        } else if tok.kind == TokKind::StringLit && tok.text.starts_with("$\"") {
            for (rs, re) in template_interp_ranges(&tok.text) {
                let slice_start = tok.start + rs;
                let slice_end = tok.start + re;
                if slice_end <= source.len() {
                    let sub_toks = lex_source(&source[slice_start..slice_end]);
                    for (si, st) in sub_toks.iter().enumerate() {
                        if st.kind == TokKind::Ident {
                            let prev_is_dot = si > 0
                                && sub_toks[si - 1].kind == TokKind::Symbol
                                && sub_toks[si - 1].text == ".";
                            if prev_is_dot {
                                continue;
                            }
                            let ident_src = &source[slice_start + st.start..slice_start + st.end];
                            used_idents.insert(ident_src);
                            if sub_toks
                                .get(si + 1)
                                .is_some_and(|n| n.kind == TokKind::Symbol && n.text == ".")
                            {
                                used_namespace_prefixes.insert(ident_src);
                            }
                        } else if st.kind == TokKind::Symbol {
                            used_ops.insert(format!("({})", st.text));
                        }
                    }
                }
            }
        } else if tok.kind == TokKind::Symbol {
            used_ops.insert(format!("({})", tok.text));
        }
    }

    // Check duplicate imports
    let mut seen_ns_paths: BTreeMap<&str, &str> = BTreeMap::new();
    let mut seen_named: BTreeSet<(&str, &str)> = BTreeSet::new();

    for imp in imports {
        match &imp.kind {
            ImportKind::Namespace { alias, .. } => {
                if let Some(prev_alias) = seen_ns_paths.insert(imp.path.as_str(), alias.as_str()) {
                    out.push(LintDiagnostic {
                        code: "DUPLICATE_IMPORT",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: imp.full_start,
                        end: imp.full_end,
                        message: format!(
                            "Module `{}` is already imported as `{prev_alias}`",
                            imp.path
                        ),
                        fix: Some(LintFix {
                            title: format!("Remove duplicate import of `{}`", imp.path),
                            edits: vec![LintEdit {
                                start: imp.full_start,
                                end: imp.line_end,
                                new_text: String::new(),
                            }],
                        }),
                    });
                }
                if !alias.starts_with('_') && !used_namespace_prefixes.contains(alias.as_str()) {
                    out.push(LintDiagnostic {
                        code: "UNUSED_IMPORT",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: imp.full_start,
                        end: imp.full_end,
                        message: format!(
                            "Unused import alias `{alias}` from \"{}\"",
                            imp.path
                        ),
                        fix: Some(LintFix {
                            title: format!("Remove unused import `{alias}`"),
                            edits: vec![LintEdit {
                                start: imp.full_start,
                                end: imp.line_end,
                                new_text: String::new(),
                            }],
                        }),
                    });
                }
            }
            ImportKind::Named { bindings, .. } => {
                if bindings.is_empty() {
                    out.push(LintDiagnostic {
                        code: "UNUSED_IMPORT",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: imp.full_start,
                        end: imp.full_end,
                        message: format!("Empty import from \"{}\"", imp.path),
                        fix: Some(LintFix {
                            title: format!("Remove empty import from \"{}\"", imp.path),
                            edits: vec![LintEdit {
                                start: imp.full_start,
                                end: imp.line_end,
                                new_text: String::new(),
                            }],
                        }),
                    });
                    continue;
                }
                let mut unused_indices = Vec::new();
                for (bi, b) in bindings.iter().enumerate() {
                    if !seen_named.insert((imp.path.as_str(), b.local_name.as_str())) {
                        out.push(LintDiagnostic {
                            code: "DUPLICATE_IMPORT",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: b.item_start,
                            end: b.item_end,
                            message: format!(
                                "`{}` is imported more than once from \"{}\"",
                                b.local_name, imp.path
                            ),
                            fix: build_remove_import_binding_fix(source, imp, bi),
                        });
                    }
                    if b.local_name.starts_with('_') {
                        continue;
                    }
                    let is_used = if b.local_name.starts_with('(') && b.local_name.ends_with(')') {
                        let inner = &b.local_name[1..b.local_name.len() - 1];
                        used_ops.contains(&b.local_name)
                            || source[body_start..].contains(inner)
                    } else {
                        used_idents.contains(b.local_name.as_str())
                    };
                    if !is_used {
                        unused_indices.push(bi);
                    }
                }
                if unused_indices.len() == bindings.len() {
                    let msg = if bindings.len() == 1 {
                        format!("Unused import `{}` from \"{}\"", bindings[0].local_name, imp.path)
                    } else {
                        format!("Unused import from \"{}\"", imp.path)
                    };
                    out.push(LintDiagnostic {
                        code: "UNUSED_IMPORT",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: imp.full_start,
                        end: imp.full_end,
                        message: msg,
                        fix: Some(LintFix {
                            title: format!("Remove unused import from \"{}\"", imp.path),
                            edits: vec![LintEdit {
                                start: imp.full_start,
                                end: imp.line_end,
                                new_text: String::new(),
                            }],
                        }),
                    });
                } else {
                    for bi in unused_indices {
                        let b = &bindings[bi];
                        out.push(LintDiagnostic {
                            code: "UNUSED_IMPORT",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: b.local_start,
                            end: b.local_end,
                            message: format!(
                                "Unused import `{}` from \"{}\"",
                                b.local_name, imp.path
                            ),
                            fix: build_remove_import_binding_fix(source, imp, bi),
                        });
                    }
                }
            }
        }
    }
}

#[derive(Clone, Debug)]
struct LocalBinding {
    name: String,
    start: usize,
    end: usize,
    scope_indent: usize,
    is_param: bool,
    used: bool,
}

fn is_keyword_or_builtin_ident(s: &str) -> bool {
    matches!(
        s,
        "func"
            | "const"
            | "let"
            | "io"
            | "type"
            | "is"
            | "data"
            | "effect"
            | "contract"
            | "opaque"
            | "import"
            | "from"
            | "as"
            | "pub"
            | "own"
            | "return"
            | "if"
            | "then"
            | "else"
            | "case"
            | "of"
            | "for"
            | "while"
            | "in"
            | "ever"
            | "break"
            | "continue"
            | "use"
            | "handler"
            | "true"
            | "false"
            | "and"
            | "or"
            | "not"
            | "self"
            | "where"
            | "implement"
            | "do"
            | "produce"
            | "fork"
            | "region"
            | "layer"
            | "test"
    )
}

/// Extract variable names introduced by a pattern slice (e.g., `x`, `(a, b)`,
/// `$Just v`, `$Map { buckets, count: c2 }`).
fn extract_pattern_bindings(toks: &[Tok]) -> Vec<(String, usize, usize)> {
    let mut out = Vec::new();
    let n = toks.len();
    let mut i = 0usize;
    let mut in_type_annot = false;
    let mut type_bracket_depth = 0usize;
    let mut brace_depth = 0usize;

    while i < n {
        let tok = &toks[i];
        if in_type_annot {
            if tok.kind == TokKind::Symbol {
                match tok.text.as_str() {
                    "(" | "[" | "#[" | "%[" | "~[" | "&[" | "{" => type_bracket_depth += 1,
                    ")" | "]" | "}" => {
                        if type_bracket_depth == 0 {
                            in_type_annot = false;
                        } else {
                            type_bracket_depth -= 1;
                        }
                    }
                    "," if type_bracket_depth == 0 => in_type_annot = false,
                    _ => {}
                }
            }
            i += 1;
            continue;
        }
        if tok.kind == TokKind::Symbol {
            match tok.text.as_str() {
                "$" => {
                    // Skip `$Constructor`
                    i += 2;
                    continue;
                }
                "^" => {
                    // Skip pinned value pattern `^name` (references outer binding, does not bind)
                    i += 2;
                    continue;
                }
                "{" => {
                    brace_depth += 1;
                    i += 1;
                    continue;
                }
                "}" => {
                    brace_depth = brace_depth.saturating_sub(1);
                    i += 1;
                    continue;
                }
                ":" if brace_depth == 0 => {
                    in_type_annot = true;
                    i += 1;
                    continue;
                }
                _ => {
                    i += 1;
                    continue;
                }
            }
        }
        if tok.kind == TokKind::Ident {
            // Inside `{ field: pat, shorthand }`:
            // if followed by `:`, `tok` is the field name, NOT a binding!
            if brace_depth > 0
                && i + 1 < n
                && toks[i + 1].kind == TokKind::Symbol
                && toks[i + 1].text == ":"
            {
                i += 2;
                continue;
            }
            let first_ch = tok.text.chars().next().unwrap_or('_');
            if first_ch.is_ascii_lowercase() && !is_keyword_or_builtin_ident(&tok.text) {
                out.push((tok.text.clone(), tok.start, tok.end));
            }
        }
        i += 1;
    }
    out
}

/// Extract parameter bindings from a top-level `func` header line (up to `=>`).
fn extract_func_params(header: &[Tok]) -> Vec<(String, usize, usize)> {
    let mut out = Vec::new();
    let n = header.len();
    let mut i = 0usize;
    // Skip modifiers + `func` + function name
    while i < n {
        if header[i].kind == TokKind::Ident
            && matches!(header[i].text.as_str(), "func" | "io")
        {
            i += 1;
            break;
        }
        i += 1;
    }
    if i >= n {
        return out;
    }
    // Skip function name (operator `(op)`, `Type.method`, or `name`)
    if header[i].kind == TokKind::Symbol && header[i].text == "(" {
        while i < n && !(header[i].kind == TokKind::Symbol && header[i].text == ")") {
            i += 1;
        }
        if i < n {
            i += 1;
        }
    } else if header[i].kind == TokKind::Ident {
        i += 1;
        if i + 1 < n
            && header[i].kind == TokKind::Symbol
            && header[i].text == "."
            && header[i + 1].kind == TokKind::Ident
        {
            i += 2;
        }
    }

    // Parse curried parameters separated by `->` until `:` (return type), `=>`, or `where`
    while i < n {
        let t = &header[i];
        if t.kind == TokKind::Symbol && (t.text == "=>" || t.text == ":") {
            break;
        }
        if t.kind == TokKind::Ident && t.text == "where" {
            break;
        }
        if t.kind == TokKind::Symbol && t.text == "->" {
            i += 1;
            continue;
        }
        if t.kind == TokKind::Symbol && t.text == "(" {
            // Find matching `)`
            let start = i + 1;
            let mut depth = 1usize;
            i += 1;
            while i < n && depth > 0 {
                if header[i].kind == TokKind::Symbol {
                    if header[i].text == "(" {
                        depth += 1;
                    } else if header[i].text == ")" {
                        depth -= 1;
                    }
                }
                i += 1;
            }
            let end = i.saturating_sub(1);
            if start < end {
                // Skip unit `()` and extract first pattern before `:`
                let slice = &header[start..end];
                if let Some(colon) = slice
                    .iter()
                    .position(|x| x.kind == TokKind::Symbol && x.text == ":")
                {
                    out.extend(extract_pattern_bindings(&slice[..colon]));
                } else {
                    out.extend(extract_pattern_bindings(slice));
                }
            }
            continue;
        }
        if t.kind == TokKind::Ident
            && !is_keyword_or_builtin_ident(&t.text)
            && t.text.chars().next().is_some_and(|c| c.is_ascii_lowercase())
        {
            out.push((t.text.clone(), t.start, t.end));
        }
        i += 1;
    }
    out
}

/// Extract parameter bindings from any `func ... =>` lambda expressions in a token slice.
fn extract_lambda_param_bindings(toks: &[Tok]) -> Vec<String> {
    let mut out = Vec::new();
    let n = toks.len();
    let mut i = 0usize;
    while i < n {
        if !(toks[i].kind == TokKind::Ident && toks[i].text == "func") {
            i += 1;
            continue;
        }
        i += 1;
        while i < n {
            let t = &toks[i];
            if t.kind == TokKind::Symbol {
                match t.text.as_str() {
                    "=>" | ":" | ")" | "]" | "}" => break,
                    "->" => {
                        i += 1;
                        continue;
                    }
                    "(" => {
                        let start = i + 1;
                        let mut depth = 1usize;
                        i += 1;
                        while i < n && depth > 0 {
                            if toks[i].kind == TokKind::Symbol {
                                if toks[i].text == "(" {
                                    depth += 1;
                                } else if toks[i].text == ")" {
                                    depth -= 1;
                                }
                            }
                            i += 1;
                        }
                        let end = i.saturating_sub(1);
                        if start < end {
                            let slice = &toks[start..end];
                            if let Some(colon) = find_top_level_token(slice, 0, TokKind::Symbol, ":")
                            {
                                for (name, _, _) in extract_pattern_bindings(&slice[..colon]) {
                                    out.push(name);
                                }
                            } else {
                                for (name, _, _) in extract_pattern_bindings(slice) {
                                    out.push(name);
                                }
                            }
                        }
                        continue;
                    }
                    "{" => {
                        let start = i;
                        let mut depth = 1usize;
                        i += 1;
                        while i < n && depth > 0 {
                            if toks[i].kind == TokKind::Symbol {
                                if toks[i].text == "{" {
                                    depth += 1;
                                } else if toks[i].text == "}" {
                                    depth -= 1;
                                }
                            }
                            i += 1;
                        }
                        for (name, _, _) in extract_pattern_bindings(&toks[start..i]) {
                            out.push(name);
                        }
                        continue;
                    }
                    "$" => {
                        i += 2;
                        continue;
                    }
                    _ => {
                        i += 1;
                        continue;
                    }
                }
            }
            if t.kind == TokKind::Ident && t.text == "where" {
                break;
            }
            if t.kind == TokKind::Ident
                && !is_keyword_or_builtin_ident(&t.text)
                && t.text.chars().next().is_some_and(|c| c.is_ascii_lowercase())
            {
                out.push(t.text.clone());
            }
            i += 1;
        }
    }
    out
}

/// Mark any pinned value-pattern references (`^name`) inside a pattern slice as read.
fn mark_pinned_pattern_refs(toks: &[Tok], bindings: &mut [LocalBinding]) {
    let n = toks.len();
    let mut i = 0usize;
    while i + 1 < n {
        if toks[i].kind == TokKind::Symbol
            && toks[i].text == "^"
            && toks[i + 1].kind == TokKind::Ident
        {
            let name = toks[i + 1].text.as_str();
            if let Some(b) = bindings.iter_mut().rev().find(|b| b.name == name) {
                b.used = true;
            }
            i += 2;
            continue;
        }
        i += 1;
    }
}

/// If `tokens[kw_idx]` is `for`, `while`, `break`, or `continue` with an immediately
/// attached `[label]` (and for `for`, not followed directly by `in` like `for[x] in xs`),
/// returns `(label_tok_idx, after_close_idx)`.
pub(crate) fn attached_loop_label_at(tokens: &[Tok], kw_idx: usize) -> Option<(usize, usize)> {
    if matches!(tokens.get(kw_idx)?.text.as_str(), "produce" | "yield") {
        return None;
    }
    attached_label_at(tokens, kw_idx)
}

/// Syntactic labels for highlighting. Loop lookup has its own namespace.
pub(crate) fn attached_label_at(tokens: &[Tok], kw_idx: usize) -> Option<(usize, usize)> {
    let kw = tokens.get(kw_idx)?;
    if kw.kind != TokKind::Ident
        || !matches!(
            kw.text.as_str(),
            "for" | "while" | "break" | "continue" | "produce" | "yield"
        )
    {
        return None;
    }
    let open = tokens.get(kw_idx + 1)?;
    let label = tokens.get(kw_idx + 2)?;
    let close = tokens.get(kw_idx + 3)?;
    if open.kind != TokKind::Symbol
        || open.text != "["
        || kw.end != open.start
        || label.kind != TokKind::Ident
        || close.kind != TokKind::Symbol
        || close.text != "]"
    {
        return None;
    }
    if kw.text == "for"
        && tokens
            .get(kw_idx + 4)
            .is_some_and(|t| t.kind == TokKind::Ident && t.text == "in")
    {
        return None;
    }
    Some((kw_idx + 2, kw_idx + 4))
}

/// If `tokens[kw_idx]` is `return[target]` (supporting `return[do]`, `return[fn]`,
/// `return[mod.fn]`), returns `(first_target_idx, after_close_idx)`.
pub(crate) fn attached_return_target_at(tokens: &[Tok], kw_idx: usize) -> Option<(usize, usize)> {
    let kw = tokens.get(kw_idx)?;
    if kw.kind != TokKind::Ident || kw.text != "return" {
        return None;
    }
    let open = tokens.get(kw_idx + 1)?;
    if open.kind != TokKind::Symbol || open.text != "[" || kw.end != open.start {
        return None;
    }
    let first = kw_idx + 2;
    if tokens.get(first)?.kind != TokKind::Ident {
        return None;
    }
    let mut i = first + 1;
    while i + 1 < tokens.len()
        && tokens[i].kind == TokKind::Symbol
        && tokens[i].text == "."
        && tokens[i + 1].kind == TokKind::Ident
    {
        i += 2;
    }
    let close = tokens.get(i)?;
    if close.kind != TokKind::Symbol || close.text != "]" {
        return None;
    }
    Some((first, i + 1))
}

fn find_top_level_colon_tok(line: &[Tok], from: usize) -> Option<usize> {
    let mut depth = 0i32;
    for (idx, t) in line.iter().enumerate().skip(from) {
        if t.kind == TokKind::Symbol {
            match t.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => depth += 1,
                ")" | "]" | "}" => depth -= 1,
                ":" if depth == 0 => return Some(idx),
                _ => {}
            }
        }
    }
    None
}

#[derive(Debug, Clone)]
pub(crate) struct TupleRebindLhs {
    pub(crate) assign_idx: usize,
    pub(crate) rebind_targets: Vec<usize>,
    pub(crate) let_pat_ranges: Vec<(usize, usize)>,
}

/// Parse a tuple rebinding LHS `(slot1, slot2, ...) := ...` starting at `toks[0] == "("`.
/// Each slot is either `let <pattern>`, `_`, or a rebound local identifier.
pub(crate) fn parse_tuple_rebind_lhs(toks: &[Tok]) -> Option<TupleRebindLhs> {
    let n = toks.len();
    if n < 5 || toks[0].kind != TokKind::Symbol || toks[0].text != "(" {
        return None;
    }
    let mut depth = 1i32;
    let mut close_idx = None;
    for (idx, tok) in toks.iter().enumerate().skip(1) {
        if tok.kind == TokKind::Symbol {
            match tok.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => depth += 1,
                ")" | "]" | "}" => {
                    depth -= 1;
                    if depth == 0 {
                        if tok.text == ")" {
                            close_idx = Some(idx);
                        }
                        break;
                    }
                }
                _ => {}
            }
        }
    }
    let close = close_idx?;
    if close + 1 >= n || toks[close + 1].kind != TokKind::Symbol || toks[close + 1].text != ":=" {
        return None;
    }

    let mut rebind_targets = Vec::new();
    let mut let_pat_ranges = Vec::new();
    let mut slot_count = 0usize;
    let mut slot_start = 1usize;
    let mut inner_depth = 0i32;

    let mut push_slot = |start: usize, end: usize| -> bool {
        if start >= end {
            return true;
        }
        slot_count += 1;
        if toks[start].kind == TokKind::Ident && toks[start].text == "let" {
            if start + 1 >= end {
                return false;
            }
            let_pat_ranges.push((start + 1, end));
            true
        } else if (end - start) % 2 == 1 && toks[start..end].iter().enumerate().all(|(i, t)| {
            if i % 2 == 0 { t.kind == TokKind::Ident } else { t.text == "." }
        }) {
            if toks[start].text != "_" {
                rebind_targets.push(start);
            }
            true
        } else {
            false
        }
    };

    for idx in 1..close {
        if toks[idx].kind == TokKind::Symbol {
            match toks[idx].text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => inner_depth += 1,
                ")" | "]" | "}" => inner_depth -= 1,
                "," if inner_depth == 0 => {
                    if !push_slot(slot_start, idx) {
                        return None;
                    }
                    slot_start = idx + 1;
                }
                _ => {}
            }
        }
    }
    if !push_slot(slot_start, close) {
        return None;
    }
    if slot_count < 2 {
        return None;
    }
    Some(TupleRebindLhs {
        assign_idx: close + 1,
        rebind_targets,
        let_pat_ranges,
    })
}

fn mark_references_in_slice(
    toks: &[Tok],
    bindings: &mut [LocalBinding],
    skip_rebind_lhs: bool,
) {
    let n = toks.len();
    // If statement is `x := expr` or `(x, let y) := expr`, skip pure rebind target
    // names and inline `let` patterns on the LHS (they are writes, not reads).
    // Indexed/field updates like `x[i] := v` or `x.f := v` still count as reads of `x`.
    let mut skip_lhs_until: usize = 0;
    let mut single_rebind_self_target: Option<&str> = None;
    if skip_rebind_lhs && n >= 2 {
        if toks[0].kind == TokKind::Ident
            && toks[1].kind == TokKind::Symbol
            && toks[1].text == ":="
        {
            skip_lhs_until = 1;
        } else if let Some(tr) = parse_tuple_rebind_lhs(toks) {
            skip_lhs_until = tr.assign_idx + 1;
            if tr.rebind_targets.len() == 1 {
                single_rebind_self_target = Some(toks[tr.rebind_targets[0]].text.as_str());
            }
            for (ps, pe) in &tr.let_pat_ranges {
                mark_pinned_pattern_refs(&toks[*ps..*pe], bindings);
            }
        }
    }

    for (idx, tok) in toks.iter().enumerate() {
        if idx < skip_lhs_until {
            continue;
        }
        if let Some(target_name) = single_rebind_self_target
            && tok.kind == TokKind::Ident
            && tok.text == "self"
            && !(idx > 0 && toks[idx - 1].kind == TokKind::Symbol && toks[idx - 1].text == ".")
        {
            for b in bindings.iter_mut().rev() {
                if b.name == target_name {
                    b.used = true;
                    break;
                }
            }
            continue;
        }
        if tok.kind == TokKind::StringLit && tok.text.starts_with("$\"") {
            for (rs, re) in template_interp_ranges(&tok.text) {
                let sub_toks = lex_source(&tok.text[rs..re]);
                mark_references_in_slice(&sub_toks, bindings, false);
            }
            continue;
        }
        if tok.kind != TokKind::Ident {
            continue;
        }
        // Loop and producer labels are not references to local values.
        if idx >= 2 && attached_label_at(toks, idx - 2).is_some_and(|(li, _)| li == idx) {
            continue;
        }
        let prev_is_dot = idx > 0
            && toks[idx - 1].kind == TokKind::Symbol
            && toks[idx - 1].text == ".";
        if prev_is_dot {
            continue;
        }
        // Check if this is a record literal field key `{ field: val }` (followed by `:`,
        // preceded by `{` or `,`). Note: shorthand `{ field }` is NOT followed by `:`
        // so it WILL correctly count as a reference!
        let next_is_colon = idx + 1 < n
            && toks[idx + 1].kind == TokKind::Symbol
            && toks[idx + 1].text == ":";
        let prev_is_record_delim = idx > 0
            && toks[idx - 1].kind == TokKind::Symbol
            && matches!(toks[idx - 1].text.as_str(), "{" | ",");
        if next_is_colon && prev_is_record_delim {
            continue;
        }

        // Mark the innermost matching active binding as used
        for b in bindings.iter_mut().rev() {
            if b.name == tok.text {
                b.used = true;
                break;
            }
        }
    }
}

fn flush_bindings_above(
    bindings: &mut Vec<LocalBinding>,
    min_indent: usize,
    out: &mut Vec<LintDiagnostic>,
) {
    let mut i = bindings.len();
    while i > 0 {
        i -= 1;
        if bindings[i].scope_indent >= min_indent {
            let b = bindings.remove(i);
            if !b.used && !b.name.starts_with('_') {
                let code = if b.is_param {
                    "UNUSED_PARAMETER"
                } else {
                    "UNUSED_LOCAL"
                };
                let label = if b.is_param {
                    "parameter"
                } else {
                    "local variable"
                };
                out.push(LintDiagnostic {
                    code,
                    severity: LintSeverity::Warning,
                    tag: Some(LintTag::Unnecessary),
                    start: b.start,
                    end: b.end,
                    message: format!(
                        "Unused {label} `{}` (prefix with `_{}` to silence)",
                        b.name, b.name
                    ),
                    fix: Some(LintFix {
                        title: format!("Prefix `{}` with `_`", b.name),
                        edits: vec![LintEdit {
                            start: b.start,
                            end: b.end,
                            new_text: format!("_{}", b.name),
                        }],
                    }),
                });
            }
        }
    }
}

/// Group tokens into non-empty lines (slices of tokens on each physical line).
pub(crate) fn split_token_lines(tokens: &[Tok]) -> Vec<&[Tok]> {
    let mut lines = Vec::new();
    let mut start = 0usize;
    for (idx, tok) in tokens.iter().enumerate() {
        if tok.kind == TokKind::Newline {
            if idx > start {
                lines.push(&tokens[start..idx]);
            }
            start = idx + 1;
        }
    }
    if start < tokens.len() {
        lines.push(&tokens[start..]);
    }
    lines
}

fn find_top_level_token(line: &[Tok], start: usize, kind: TokKind, text: &str) -> Option<usize> {
    let mut depth = 0i32;
    for (idx, t) in line.iter().enumerate().skip(start) {
        if depth == 0 && t.kind == kind && t.text == text {
            return Some(idx);
        }
        if t.kind == TokKind::Symbol {
            match t.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => depth += 1,
                ")" | "]" | "}" => depth = (depth - 1).max(0),
                _ => {}
            }
        }
    }
    None
}

fn lint_function_bodies(tokens: &[Tok], decls: &[ParsedDecl], out: &mut Vec<LintDiagnostic>) {
    let lines = split_token_lines(tokens);

    for decl in decls {
        if decl.kind != "func" && decl.kind != "test" {
            continue;
        }
        // Collect all lines belonging to this declaration
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .copied()
            .filter(|l| l[0].start >= decl.decl_start && l[0].start < decl.decl_end)
            .collect();
        if decl_lines.is_empty() {
            continue;
        }

        let mut bindings: Vec<LocalBinding> = Vec::new();

        // Extract parameters from the header line (skip `implement` methods and entry points)
        let header = decl_lines[0];
        let arrow_pos = header
            .iter()
            .position(|t| t.kind == TokKind::Symbol && t.text == "=>");

        if decl.kind == "func" && !decl.is_implement {
            let hdr_slice = arrow_pos.map(|p| &header[..p]).unwrap_or(header);
            for (name, start, end) in extract_func_params(hdr_slice) {
                bindings.push(LocalBinding {
                    name,
                    start,
                    end,
                    scope_indent: 0,
                    is_param: true,
                    used: false,
                });
            }
        }

        // If single-expression function (`func f x => expr`), mark references on RHS of `=>`
        if let Some(pos) = arrow_pos {
            if pos + 1 < header.len() {
                mark_references_in_slice(&header[pos + 1..], &mut bindings, false);
            }
        }

        // Walk body lines (indentation > 0).
        // Defer committing `let` / `use` bindings until the RHS finishes (next statement at
        // `indent <= bind_indent` with balanced delimiters) so multi-line RHS expressions
        // such as `let (a, arena) = case ... of\n  $Nothing => atom arena ...` and
        // `let $Just x = ... else:\n  ...` resolve references against the outer scope first.
        let mut delim_depth: i32 = 0;
        let mut pending_lets: Vec<(usize, Vec<(String, usize, usize)>)> = Vec::new();

        let commit_pending = |pending: &mut Vec<(usize, Vec<(String, usize, usize)>)>,
                              bindings: &mut Vec<LocalBinding>,
                              min_indent: usize,
                              out: &mut Vec<LintDiagnostic>| {
            while let Some((bind_indent, _)) = pending.last() {
                if *bind_indent < min_indent {
                    break;
                }
                let (bind_indent, pats) = pending.pop().unwrap();
                for (name, start, end) in pats {
                    if let Some(pos) = bindings
                        .iter()
                        .rposition(|b| b.name == name && b.scope_indent == bind_indent)
                    {
                        let old = bindings.remove(pos);
                        if !old.used && !old.name.starts_with('_') {
                            out.push(LintDiagnostic {
                                code: "UNUSED_LOCAL",
                                severity: LintSeverity::Warning,
                                tag: Some(LintTag::Unnecessary),
                                start: old.start,
                                end: old.end,
                                message: format!(
                                    "Unused local variable `{}` (prefix with `_{}` to silence)",
                                    old.name, old.name
                                ),
                                fix: Some(LintFix {
                                    title: format!("Prefix `{}` with `_`", old.name),
                                    edits: vec![LintEdit {
                                        start: old.start,
                                        end: old.end,
                                        new_text: format!("_{}", old.name),
                                    }],
                                }),
                            });
                        }
                    }
                    bindings.push(LocalBinding {
                        name,
                        start,
                        end,
                        scope_indent: bind_indent,
                        is_param: false,
                        used: false,
                    });
                }
            }
        };

        for line in decl_lines.iter().skip(1) {
            let indent = line[0].indent;
            let starts_with_close = line[0].kind == TokKind::Symbol
                && matches!(line[0].text.as_str(), "}" | ")" | "]");
            // Commit finished `let` RHS bindings and flush strictly deeper scopes at statement boundaries.
            if delim_depth == 0 && !starts_with_close {
                commit_pending(&mut pending_lets, &mut bindings, indent, out);
                flush_bindings_above(&mut bindings, indent + 1, out);
            }

            let line_delta: i32 = line
                .iter()
                .map(|t| {
                    if t.kind == TokKind::Symbol {
                        match t.text.as_str() {
                            "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => 1,
                            ")" | "]" | "}" => -1,
                            _ => 0,
                        }
                    } else {
                        0
                    }
                })
                .sum();

            if delim_depth > 0 || starts_with_close {
                mark_references_in_slice(line, &mut bindings, false);
                delim_depth = (delim_depth + line_delta).max(0);
                continue;
            }

            let first = &line[0];
            if first.kind == TokKind::Ident && first.text == "let" {
                // `let <pat> = <rhs> [else:]`
                if let Some(eq_idx) = find_top_level_token(line, 1, TokKind::Symbol, "=") {
                    // Evaluate RHS and any pinned `^name` pattern refs first so
                    // `let x = transform x` and `let [^k, v] = xs else:` mark outer names used!
                    mark_references_in_slice(&line[eq_idx + 1..], &mut bindings, false);
                    mark_pinned_pattern_refs(&line[1..eq_idx], &mut bindings);
                    let new_pats = extract_pattern_bindings(&line[1..eq_idx]);
                    pending_lets.push((indent, new_pats));
                    delim_depth = (delim_depth + line_delta).max(0);
                    continue;
                }
            } else if first.kind == TokKind::Ident && first.text == "use" {
                if let Some(la_idx) = find_top_level_token(line, 1, TokKind::Symbol, "<-")
                    .or_else(|| find_top_level_token(line, 1, TokKind::Symbol, "<~"))
                {
                    mark_references_in_slice(&line[la_idx + 1..], &mut bindings, false);
                    mark_pinned_pattern_refs(&line[1..la_idx], &mut bindings);
                    let new_pats = extract_pattern_bindings(&line[1..la_idx]);
                    pending_lets.push((indent, new_pats));
                    delim_depth = (delim_depth + line_delta).max(0);
                    continue;
                }
            } else if first.kind == TokKind::Ident && first.text == "for" {
                let pat_start = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
                if let Some(in_idx) = find_top_level_token(line, pat_start, TokKind::Ident, "in") {
                    let (pat_end, _is_in_place) = for_pat_end_and_in_place(line, pat_start, in_idx);
                    let colon_idx = find_top_level_colon_tok(line, in_idx + 1);
                    let src_end = colon_idx.unwrap_or(line.len());
                    mark_references_in_slice(&line[in_idx + 1..src_end], &mut bindings, false);
                    mark_pinned_pattern_refs(&line[pat_start..pat_end], &mut bindings);
                    for (name, start, end) in extract_pattern_bindings(&line[pat_start..pat_end]) {
                        bindings.push(LocalBinding {
                            name,
                            start,
                            end,
                            scope_indent: indent + 1,
                            is_param: false,
                            used: false,
                        });
                    }
                    if let Some(ci) = colon_idx
                        && ci + 1 < line.len()
                    {
                        mark_references_in_slice(&line[ci + 1..], &mut bindings, true);
                    }
                    delim_depth = (delim_depth + line_delta).max(0);
                    continue;
                }
            } else if first.kind == TokKind::Ident
                && matches!(first.text.as_str(), "if" | "else" | "while")
                && let Some(let_idx) = if first.text == "while" {
                    let after_lbl =
                        attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
                    if line
                        .get(after_lbl)
                        .is_some_and(|t| t.kind == TokKind::Ident && t.text == "let")
                    {
                        Some(after_lbl)
                    } else {
                        None
                    }
                } else if line.len() > 2
                    && line[1].kind == TokKind::Ident
                    && line[1].text == "let"
                {
                    Some(1usize)
                } else if first.text == "else"
                    && line.len() > 3
                    && line[1].kind == TokKind::Ident
                    && line[1].text == "if"
                    && line[2].kind == TokKind::Ident
                    && line[2].text == "let"
                {
                    Some(2usize)
                } else {
                    None
                }
            {
                if let Some(eq_idx) = find_top_level_token(line, let_idx + 1, TokKind::Symbol, "=") {
                    let colon_idx = find_top_level_colon_tok(line, eq_idx + 1);
                    let rhs_end = colon_idx.unwrap_or(line.len());
                    mark_references_in_slice(&line[eq_idx + 1..rhs_end], &mut bindings, false);
                    mark_pinned_pattern_refs(&line[let_idx + 1..eq_idx], &mut bindings);
                    for (name, start, end) in extract_pattern_bindings(&line[let_idx + 1..eq_idx]) {
                        bindings.push(LocalBinding {
                            name,
                            start,
                            end,
                            scope_indent: indent + 1,
                            is_param: false,
                            used: false,
                        });
                    }
                    if let Some(ci) = colon_idx
                        && ci + 1 < line.len()
                    {
                        mark_references_in_slice(&line[ci + 1..], &mut bindings, true);
                    }
                    delim_depth = (delim_depth + line_delta).max(0);
                    continue;
                }
            }

            // Tuple rebinding `(q, let popped) := self.pop_front`
            if let Some(tr) = parse_tuple_rebind_lhs(line) {
                mark_references_in_slice(line, &mut bindings, true);
                let mut new_pats = Vec::new();
                for (ps, pe) in &tr.let_pat_ranges {
                    new_pats.extend(extract_pattern_bindings(&line[*ps..*pe]));
                }
                if !new_pats.is_empty() {
                    pending_lets.push((indent, new_pats));
                }
                delim_depth = (delim_depth + line_delta).max(0);
                continue;
            }

            // General line: mark references (skipping bare `x :=` LHS)
            mark_references_in_slice(line, &mut bindings, true);
            delim_depth = (delim_depth + line_delta).max(0);
        }

    // Commit any trailing `let` bindings and flush remaining bindings at function exit
        commit_pending(&mut pending_lets, &mut bindings, 0, out);
        flush_bindings_above(&mut bindings, 0, out);
    }
}

/// Find a rebinding statement (`root := rhs`, `root.f := rhs`, `root[i] := rhs`, including
/// inline clauses after `:` or `=>`) in a token slice. Returns `(root_idx, assign_idx)`.
fn find_rebind_in_slice(toks: &[Tok]) -> Option<(usize, usize)> {
    let mut depth = 0i32;
    let mut stmt_start = 0usize;
    for (idx, tok) in toks.iter().enumerate() {
        if tok.kind == TokKind::Symbol {
            match tok.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => depth += 1,
                ")" | "]" | "}" => depth -= 1,
                ":" | "=>" if depth == 0 => {
                    stmt_start = idx + 1;
                }
                ":=" if depth == 0 => {
                    if stmt_start >= idx || toks[stmt_start].kind != TokKind::Ident {
                        return None;
                    }
                    // Verify `toks[stmt_start + 1 .. idx]` is a valid place selector chain:
                    // `.field` / `.0` or `[...]`.
                    let mut p = stmt_start + 1;
                    while p < idx {
                        if toks[p].kind == TokKind::Symbol && toks[p].text == "." {
                            if p + 1 >= idx
                                || !matches!(toks[p + 1].kind, TokKind::Ident | TokKind::Number)
                            {
                                return None;
                            }
                            p += 2;
                        } else if toks[p].kind == TokKind::Symbol && toks[p].text == "[" {
                            let mut d = 1i32;
                            p += 1;
                            while p < idx && d > 0 {
                                if toks[p].kind == TokKind::Symbol {
                                    match toks[p].text.as_str() {
                                        "[" | "#[" | "%[" | "~[" | "&[" | "@[" => d += 1,
                                        "]" => d -= 1,
                                        _ => {}
                                    }
                                }
                                p += 1;
                            }
                            if d != 0 {
                                return None;
                            }
                        } else {
                            return None;
                        }
                    }
                    return Some((stmt_start, idx));
                }
                _ => {}
            }
        }
    }
    None
}

/// Returns true if `toks` reads identifier `name` (or `self` when `toks` is a rebinding
/// rooted at `name`!). Skips the rebind LHS root itself (while still checking indices
/// inside `name[idx] := ...`), field names `.name`, record keys `{ name: ... }`, and
/// attached loop labels `for[name]`.
fn slice_reads_ident(toks: &[Tok], name: &str) -> bool {
    if let Some(tr) = parse_tuple_rebind_lhs(toks) {
        for (ps, pe) in &tr.let_pat_ranges {
            for idx in ps + 1..*pe {
                if toks[idx].kind == TokKind::Ident
                    && toks[idx].text == name
                    && toks[idx - 1].kind == TokKind::Symbol
                    && toks[idx - 1].text == "^"
                {
                    return true;
                }
            }
        }
        let single_is_name = tr.rebind_targets.len() == 1 && toks[tr.rebind_targets[0]].text == name;
        let rhs = &toks[tr.assign_idx + 1..];
        if single_is_name
            && rhs.iter().enumerate().any(|(i, t)| {
                t.kind == TokKind::Ident
                    && t.text == "self"
                    && !(i > 0 && rhs[i - 1].kind == TokKind::Symbol && rhs[i - 1].text == ".")
            })
        {
            return true;
        }
        return slice_reads_ident(rhs, name);
    }
    let rebind = find_rebind_in_slice(toks);
    let rebind_is_name = rebind.is_some_and(|(r, _)| toks[r].text == name);
    let n = toks.len();

    // If the line starts with `let <pat> = <rhs>` / `use <pat> <- <rhs>`, only the RHS
    // and pinned `^name` pattern refs read the outer `name`.
    let (scan_start, pat_end) = if n >= 2 && toks[0].kind == TokKind::Ident && toks[0].text == "let"
    {
        if let Some(eq) = toks
            .iter()
            .position(|t| t.kind == TokKind::Symbol && t.text == "=")
        {
            (eq + 1, Some((1usize, eq)))
        } else {
            (0, None)
        }
    } else if n >= 2 && toks[0].kind == TokKind::Ident && toks[0].text == "use" {
        if let Some(la) = find_top_level_token(toks, 1, TokKind::Symbol, "<-")
            .or_else(|| find_top_level_token(toks, 1, TokKind::Symbol, "<~"))
        {
            (la + 1, Some((1usize, la)))
        } else {
            (0, None)
        }
    } else if n >= 2 && toks[0].kind == TokKind::Ident && toks[0].text == "for" {
        let pat_start = attached_loop_label_at(toks, 0).map_or(1, |(_, after)| after);
        if let Some(in_idx) = toks
            .iter()
            .enumerate()
            .skip(pat_start)
            .find(|(_, t)| t.kind == TokKind::Ident && t.text == "in")
            .map(|(i, _)| i)
        {
            let (pat_end, _) = for_pat_end_and_in_place(toks, pat_start, in_idx);
            (in_idx + 1, Some((pat_start, pat_end)))
        } else {
            (0, None)
        }
    } else {
        (0, None)
    };

    if let Some((ps, pe)) = pat_end {
        for idx in ps + 1..pe {
            if toks[idx].kind == TokKind::Ident
                && toks[idx].text == name
                && toks[idx - 1].kind == TokKind::Symbol
                && toks[idx - 1].text == "^"
            {
                return true;
            }
        }
    }

    for (idx, tok) in toks.iter().enumerate().skip(scan_start) {
        if let Some((root_idx, assign_idx)) = rebind {
            if rebind_is_name && idx == root_idx {
                continue;
            }
            if rebind_is_name && idx > assign_idx && tok.kind == TokKind::Ident && tok.text == "self"
            {
                return true;
            }
        }
        if tok.kind == TokKind::StringLit && tok.text.starts_with("$\"") {
            for (rs, re) in template_interp_ranges(&tok.text) {
                let sub_toks = lex_source(&tok.text[rs..re]);
                if slice_reads_ident(&sub_toks, name) {
                    return true;
                }
            }
            continue;
        }
        if tok.kind != TokKind::Ident || tok.text != name {
            continue;
        }
        if idx >= 2 && attached_label_at(toks, idx - 2).is_some_and(|(li, _)| li == idx) {
            continue;
        }
        let prev_is_dot = idx > 0 && toks[idx - 1].kind == TokKind::Symbol && toks[idx - 1].text == ".";
        if prev_is_dot {
            continue;
        }
        let next_is_colon =
            idx + 1 < n && toks[idx + 1].kind == TokKind::Symbol && toks[idx + 1].text == ":";
        let prev_is_record_delim = idx > 0
            && toks[idx - 1].kind == TokKind::Symbol
            && matches!(toks[idx - 1].text.as_str(), "{" | ",");
        if next_is_colon && prev_is_record_delim {
            continue;
        }
        return true;
    }
    false
}

/// Extract pattern bindings introduced by a statement line (`let`, `use`, `for`, `if let`, `else let`),
/// along with the indent at which those bindings are visible.
fn line_introduced_bindings(line: &[Tok]) -> Option<(usize, Vec<String>)> {
    let indent = line[0].indent;
    let first = &line[0];
    if first.kind == TokKind::Ident && first.text == "let" {
        let eq = line
            .iter()
            .position(|t| t.kind == TokKind::Symbol && t.text == "=")?;
        let names = extract_pattern_bindings(&line[1..eq])
            .into_iter()
            .map(|(n, _, _)| n)
            .collect();
        return Some((indent, names));
    }
    if let Some(tr) = parse_tuple_rebind_lhs(line)
        && !tr.let_pat_ranges.is_empty()
    {
        let mut names = Vec::new();
        for (ps, pe) in &tr.let_pat_ranges {
            names.extend(
                extract_pattern_bindings(&line[*ps..*pe])
                    .into_iter()
                    .map(|(n, _, _)| n),
            );
        }
        if !names.is_empty() {
            return Some((indent, names));
        }
    }
    if first.kind == TokKind::Ident && first.text == "use" {
        let la = find_top_level_token(line, 1, TokKind::Symbol, "<-")
            .or_else(|| find_top_level_token(line, 1, TokKind::Symbol, "<~"))?;
        let names = extract_pattern_bindings(&line[1..la])
            .into_iter()
            .map(|(n, _, _)| n)
            .collect();
        return Some((indent, names));
    }
    if first.kind == TokKind::Ident && first.text == "for" {
        let pat_start = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
        let in_idx = line
            .iter()
            .enumerate()
            .skip(pat_start)
            .find(|(_, t)| t.kind == TokKind::Ident && t.text == "in")
            .map(|(i, _)| i)?;
        let (pat_end, _) = for_pat_end_and_in_place(line, pat_start, in_idx);
        let names = extract_pattern_bindings(&line[pat_start..pat_end])
            .into_iter()
            .map(|(n, _, _)| n)
            .collect();
        return Some((indent + 1, names));
    }
    if first.kind == TokKind::Ident && matches!(first.text.as_str(), "if" | "else" | "while") {
        let let_idx = if first.text == "while" {
            let after_lbl = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
            if line
                .get(after_lbl)
                .is_some_and(|t| t.kind == TokKind::Ident && t.text == "let")
            {
                Some(after_lbl)
            } else {
                None
            }
        } else if line.len() > 2 && line[1].kind == TokKind::Ident && line[1].text == "let" {
            Some(1usize)
        } else if first.text == "else"
            && line.len() > 3
            && line[1].kind == TokKind::Ident
            && line[1].text == "if"
            && line[2].kind == TokKind::Ident
            && line[2].text == "let"
        {
            Some(2usize)
        } else {
            None
        }?;
        let eq = line
            .iter()
            .enumerate()
            .skip(let_idx + 1)
            .find(|(_, t)| t.kind == TokKind::Symbol && t.text == "=")
            .map(|(i, _)| i)?;
        let names = extract_pattern_bindings(&line[let_idx + 1..eq])
            .into_iter()
            .map(|(n, _, _)| n)
            .collect();
        return Some((indent + 1, names));
    }
    None
}

fn for_pat_end_and_in_place(line: &[Tok], pat_start: usize, in_idx: usize) -> (usize, bool) {
    if in_idx > pat_start
        && line[in_idx - 1].kind == TokKind::Symbol
        && line[in_idx - 1].text == ":="
    {
        (in_idx - 1, true)
    } else {
        (in_idx, false)
    }
}

/// If `line` is an in-place update loop header `for[lbl?] pat := in root...`, return `root`.
fn in_place_for_place_root(line: &[Tok]) -> Option<&str> {
    if line.is_empty() || line[0].kind != TokKind::Ident || line[0].text != "for" {
        return None;
    }
    let pat_start = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
    let in_idx = find_top_level_token(line, pat_start, TokKind::Ident, "in")?;
    let (_, is_in_place) = for_pat_end_and_in_place(line, pat_start, in_idx);
    if !is_in_place || in_idx + 1 >= line.len() || line[in_idx + 1].kind != TokKind::Ident {
        return None;
    }
    Some(line[in_idx + 1].text.as_str())
}

fn slice_has_top_level_range(toks: &[Tok]) -> bool {
    let mut depth = 0i32;
    for tok in toks {
        if tok.kind == TokKind::Symbol {
            match tok.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => depth += 1,
                ")" | "]" | "}" => depth -= 1,
                ".." if depth == 0 => return true,
                _ => {}
            }
        }
    }
    false
}

/// Emit `LOOP_ELEMENT_REBIND` when a `for`-loop pattern binding is rebound (`t := ...`,
/// `t.field := ...`, `t[i] := ...`) and never read afterward (neither later in the loop
/// body nor across a backedge of an enclosing inner `while`/`for` loop).
fn lint_loop_element_rebinds(
    tokens: &[Tok],
    decls: &[ParsedDecl],
    out: &mut Vec<LintDiagnostic>,
    suppressed_unused_for_spans: &mut Vec<(usize, usize)>,
) {
    let lines = split_token_lines(tokens);

    for decl in decls {
        if decl.kind != "func" && decl.kind != "test" {
            continue;
        }
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .copied()
            .filter(|l| l[0].start >= decl.decl_start && l[0].start < decl.decl_end)
            .collect();

        for (li, line) in decl_lines.iter().enumerate().skip(1) {
            if line[0].kind != TokKind::Ident || line[0].text != "for" {
                continue;
            }
            let pat_start = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
            let Some(in_idx) = find_top_level_token(line, pat_start, TokKind::Ident, "in") else {
                continue;
            };
            let (pat_end, is_in_place) = for_pat_end_and_in_place(line, pat_start, in_idx);
            let colon_idx = find_top_level_colon_tok(line, in_idx + 1);
            let src_end = colon_idx.unwrap_or(line.len());
            let is_range = slice_has_top_level_range(&line[in_idx + 1..src_end]);
            let loop_bindings = extract_pattern_bindings(&line[pat_start..pat_end]);
            if loop_bindings.is_empty() {
                continue;
            }

            // Single-line `for pat [:=] in src: body`
            if let Some(ci) = colon_idx
                && ci + 1 < line.len()
            {
                let inline_body = &line[ci + 1..];
                if is_in_place {
                    let mut updated_any = false;
                    if let Some((root_idx, _)) = find_rebind_in_slice(inline_body) {
                        let root_name = &inline_body[root_idx].text;
                        if let Some((_, b_start, b_end)) =
                            loop_bindings.iter().find(|(n, _, _)| n == root_name)
                        {
                            suppressed_unused_for_spans.push((*b_start, *b_end));
                            updated_any = true;
                        }
                    } else if let Some(inner_root) = in_place_for_place_root(inline_body)
                        && let Some((_, b_start, b_end)) =
                            loop_bindings.iter().find(|(n, _, _)| n == inner_root)
                    {
                        suppressed_unused_for_spans.push((*b_start, *b_end));
                        updated_any = true;
                    }
                    if !updated_any {
                        let assign_tok = &line[in_idx - 1];
                        out.push(LintDiagnostic {
                            code: "UNUSED_IN_PLACE_UPDATE",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: assign_tok.start,
                            end: assign_tok.end,
                            message: "In-place update loop (`for ... := in ...:`) never rebinds any element binding; use `for ... in ...:` for read-only iteration".to_string(),
                            fix: None,
                        });
                    }
                    continue;
                }
                if let Some((root_idx, _)) = find_rebind_in_slice(inline_body) {
                    let root_name = &inline_body[root_idx].text;
                    if let Some((_, b_start, b_end)) =
                        loop_bindings.iter().find(|(n, _, _)| n == root_name)
                    {
                        suppressed_unused_for_spans.push((*b_start, *b_end));
                        let msg = if is_range {
                            format!(
                                "Rebinding loop index `{root_name}` does not affect iteration and is never read afterward"
                            )
                        } else {
                            format!(
                                "Rebinding loop variable `{root_name}` does not update the iterated collection (only rebinds the loop-local copy, which is never read afterward); use `for {root_name} := in ...:` to update elements in place"
                            )
                        };
                        out.push(LintDiagnostic {
                            code: "LOOP_ELEMENT_REBIND",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: inline_body[root_idx].start,
                            end: inline_body.last().unwrap().end,
                            message: msg,
                            fix: None,
                        });
                    }
                }
                continue;
            }

            // Multi-line `for` body: collect all lines belonging to this loop.
            let for_indent = line[0].indent;
            let body_start = li + 1;
            let mut body_end = body_start;
            let mut depth = 0i32;
            while body_end < decl_lines.len() {
                let bl = decl_lines[body_end];
                let starts_with_close = bl[0].kind == TokKind::Symbol
                    && matches!(bl[0].text.as_str(), "}" | ")" | "]");
                if depth == 0 && !starts_with_close && bl[0].indent <= for_indent {
                    break;
                }
                depth = (depth + line_delim_delta(bl)).max(0);
                body_end += 1;
            }
            if body_start >= body_end {
                continue;
            }
            let body = &decl_lines[body_start..body_end];

            if is_in_place {
                let mut any_pattern_updated = false;
                for (name, b_start, b_end) in &loop_bindings {
                    if name.starts_with('_') {
                        continue;
                    }
                    let mut shadow_indents: Vec<usize> = Vec::new();
                    let mut d_depth = 0i32;
                    let mut updated_this = false;
                    for &bl in body {
                        let indent = bl[0].indent;
                        let starts_with_close = bl[0].kind == TokKind::Symbol
                            && matches!(bl[0].text.as_str(), "}" | ")" | "]");
                        if d_depth == 0 && !starts_with_close {
                            shadow_indents.retain(|&si| si <= indent);
                        }
                        if d_depth > 0 || starts_with_close {
                            d_depth = (d_depth + line_delim_delta(bl)).max(0);
                            continue;
                        }
                        if shadow_indents.is_empty() {
                            if let Some((root_idx, _)) = find_rebind_in_slice(bl)
                                && bl[root_idx].text == *name
                            {
                                updated_this = true;
                            } else if in_place_for_place_root(bl) == Some(name.as_str()) {
                                updated_this = true;
                            }
                        }
                        if let Some((sh_ind, names)) = line_introduced_bindings(bl)
                            && names.iter().any(|n| n == name)
                        {
                            shadow_indents.push(sh_ind);
                        }
                        d_depth = (d_depth + line_delim_delta(bl)).max(0);
                    }
                    if updated_this {
                        suppressed_unused_for_spans.push((*b_start, *b_end));
                        any_pattern_updated = true;
                    }
                }
                if !any_pattern_updated {
                    let assign_tok = &line[in_idx - 1];
                    out.push(LintDiagnostic {
                        code: "UNUSED_IN_PLACE_UPDATE",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: assign_tok.start,
                        end: assign_tok.end,
                        message: "In-place update loop (`for ... := in ...:`) never rebinds any element binding; use `for ... in ...:` for read-only iteration".to_string(),
                        fix: None,
                    });
                }
                continue;
            }

            // Precompute statement ranges (grouping multi-line bracketed or `of`-block RHSes)
            // and inner loop spans (`while` / `for` inside this `for` body).
            let mut inner_loops: Vec<(usize, usize, usize)> = Vec::new(); // (start, end, indent)
            for (bi, bl) in body.iter().enumerate() {
                if bl[0].kind == TokKind::Ident && matches!(bl[0].text.as_str(), "while" | "for") {
                    let l_indent = bl[0].indent;
                    let mut le = bi + 1;
                    let mut d = line_delim_delta(bl).max(0);
                    while le < body.len() {
                        let cl = body[le];
                        let sc = cl[0].kind == TokKind::Symbol
                            && matches!(cl[0].text.as_str(), "}" | ")" | "]");
                        if d == 0 && !sc && cl[0].indent <= l_indent {
                            break;
                        }
                        d = (d + line_delim_delta(cl)).max(0);
                        le += 1;
                    }
                    inner_loops.push((bi, le, l_indent));
                }
            }

            for (name, b_start, b_end) in &loop_bindings {
                if name.starts_with('_') {
                    continue;
                }
                let mut shadow_indents: Vec<usize> = Vec::new();
                let mut d_depth = 0i32;
                let mut bi = 0usize;
                while bi < body.len() {
                    let bl = body[bi];
                    let indent = bl[0].indent;
                    let starts_with_close = bl[0].kind == TokKind::Symbol
                        && matches!(bl[0].text.as_str(), "}" | ")" | "]");
                    if d_depth == 0 && !starts_with_close {
                        shadow_indents.retain(|&si| si <= indent);
                    }
                    if d_depth > 0 || starts_with_close {
                        d_depth = (d_depth + line_delim_delta(bl)).max(0);
                        bi += 1;
                        continue;
                    }

                    let shadowed = !shadow_indents.is_empty();
                    if !shadowed
                        && let Some((root_idx, _)) = find_rebind_in_slice(bl)
                        && bl[root_idx].text == *name
                    {
                        // Determine where this rebind statement ends (including any multi-line RHS).
                        let mut stmt_end = bi + 1;
                        let mut rd = line_delim_delta(bl).max(0);
                        let ends_with_open_rhs = bl.last().is_some_and(|t| {
                            (t.kind == TokKind::Symbol && matches!(t.text.as_str(), ":=" | "=>"))
                                || (t.kind == TokKind::Ident && t.text == "of")
                        });
                        while stmt_end < body.len() {
                            let nl = body[stmt_end];
                            let sc = nl[0].kind == TokKind::Symbol
                                && matches!(nl[0].text.as_str(), "}" | ")" | "]");
                            if rd > 0 || sc || (ends_with_open_rhs && nl[0].indent > indent) {
                                rd = (rd + line_delim_delta(nl)).max(0);
                                stmt_end += 1;
                            } else {
                                break;
                            }
                        }

                        // 1. Check if `name` is read anywhere later in this `for` body
                        // (respecting shadowing by inner `let name = ...`).
                        let mut read_later = false;
                        let mut scan_shadows: Vec<usize> = Vec::new();
                        let mut sd = 0i32;
                        for &sl in &body[stmt_end..] {
                            let s_indent = sl[0].indent;
                            let sc = sl[0].kind == TokKind::Symbol
                                && matches!(sl[0].text.as_str(), "}" | ")" | "]");
                            if sd == 0 && !sc {
                                scan_shadows.retain(|&si| si <= s_indent);
                            }
                            if scan_shadows.is_empty() && slice_reads_ident(sl, name) {
                                read_later = true;
                                break;
                            }
                            if sd == 0
                                && !sc
                                && let Some((sh_ind, names)) = line_introduced_bindings(sl)
                                && names.iter().any(|n| n == name)
                            {
                                scan_shadows.push(sh_ind);
                            }
                            sd = (sd + line_delim_delta(sl)).max(0);
                        }

                        // 2. Check if this rebind is inside an inner `while`/`for` loop whose
                        // header or earlier/other statements read `name` across the backedge.
                        let mut read_by_inner_loop = false;
                        if !read_later {
                            for &(ls, le, _) in &inner_loops {
                                if bi >= ls && bi < le {
                                    for (j, &ll) in body[ls..le].iter().enumerate() {
                                        let abs_j = ls + j;
                                        if abs_j >= bi && abs_j < stmt_end {
                                            continue;
                                        }
                                        if slice_reads_ident(ll, name) {
                                            read_by_inner_loop = true;
                                            break;
                                        }
                                    }
                                    if read_by_inner_loop {
                                        break;
                                    }
                                }
                            }
                        }

                        if !read_later && !read_by_inner_loop {
                            suppressed_unused_for_spans.push((*b_start, *b_end));
                            let msg = if is_range {
                                format!(
                                    "Rebinding loop index `{name}` does not affect iteration and is never read afterward"
                                )
                            } else {
                                format!(
                                    "Rebinding loop variable `{name}` does not update the iterated collection (only rebinds the loop-local copy, which is never read afterward); use `for {name} := in ...:` to update elements in place"
                                )
                            };
                            out.push(LintDiagnostic {
                                code: "LOOP_ELEMENT_REBIND",
                                severity: LintSeverity::Warning,
                                tag: Some(LintTag::Unnecessary),
                                start: bl[root_idx].start,
                                end: bl.last().unwrap().end,
                                message: msg,
                                fix: None,
                            });
                        }
                    }

                    if let Some((sh_ind, names)) = line_introduced_bindings(bl)
                        && names.iter().any(|n| n == name)
                    {
                        shadow_indents.push(sh_ind);
                    }
                    d_depth = (d_depth + line_delim_delta(bl)).max(0);
                    bi += 1;
                }
            }
        }
    }
}

fn line_delim_delta(line: &[Tok]) -> i32 {
    line.iter()
        .map(|t| {
            if t.kind == TokKind::Symbol {
                match t.text.as_str() {
                    "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => 1,
                    ")" | "]" | "}" => -1,
                    _ => 0,
                }
            } else {
                0
            }
        })
        .sum()
}

/// Check if a suite of lines (all with indent >= suite_indent) unconditionally exits
/// and emit `UNREACHABLE_CODE` / `UNREACHABLE_MATCH_ARM` diagnostics.
fn check_suite_reachability(
    lines: &[&[Tok]],
    start_idx: usize,
    suite_indent: usize,
    out: &mut Vec<LintDiagnostic>,
) -> (usize, bool) {
    let mut i = start_idx;
    let mut exited = false;
    let mut reported_unreachable = false;
    let mut delim_depth: i32 = 0;

    while i < lines.len() {
        let line = lines[i];
        let indent = line[0].indent;
        let starts_with_close = line[0].kind == TokKind::Symbol
            && matches!(line[0].text.as_str(), "}" | ")" | "]");
        if delim_depth > 0 || starts_with_close {
            delim_depth = (delim_depth + line_delim_delta(line)).max(0);
            i += 1;
            continue;
        }
        if indent < suite_indent {
            break;
        }
        if indent > suite_indent {
            // Continuation line or nested block belonging to previous statement
            delim_depth = (delim_depth + line_delim_delta(line)).max(0);
            i += 1;
            continue;
        }

        let first = &line[0];
        let is_else = first.kind == TokKind::Ident && first.text == "else";
        if is_else {
            // Handled by the `if` statement below
            break;
        }

        if exited && !reported_unreachable {
            out.push(LintDiagnostic {
                code: "UNREACHABLE_CODE",
                severity: LintSeverity::Warning,
                tag: Some(LintTag::Unnecessary),
                start: line[0].start,
                end: line.last().map(|t| t.end).unwrap_or(line[0].end),
                message: "Unreachable code after unconditional exit".to_string(),
                fix: None,
            });
            reported_unreachable = true;
        }

        // Check if this statement exits unconditionally
        let line_ends_with_colon = line
            .last()
            .is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":");
        let line_ends_with_of = line
            .last()
            .is_some_and(|t| t.kind == TokKind::Ident && t.text == "of");

        if first.kind == TokKind::Ident
            && matches!(first.text.as_str(), "return" | "break" | "continue" | "panic")
        {
            exited = true;
            delim_depth = (delim_depth + line_delim_delta(line)).max(0);
            i += 1;
            // Skip any indented continuation lines or open delimiter blocks of a multi-line `return`
            while i < lines.len() && (delim_depth > 0 || lines[i][0].indent > suite_indent) {
                delim_depth = (delim_depth + line_delim_delta(lines[i])).max(0);
                i += 1;
            }
            continue;
        }

        // Compound `if ...:` (multi-line or single-line) with `else if` / `else let` / `else:` chain
        if first.kind == TokKind::Ident
            && first.text == "if"
            && let Some(if_colon) = find_top_level_colon_tok(line, 1)
        {
            let mut all_branches_exit = true;
            let mut has_else = false;

            if if_colon + 1 < line.len() {
                let inline_first = &line[if_colon + 1];
                let inline_exits = inline_first.kind == TokKind::Ident
                    && matches!(
                        inline_first.text.as_str(),
                        "return" | "break" | "continue" | "panic"
                    );
                all_branches_exit &= inline_exits;
                i += 1;
            } else {
                i += 1;
                if i < lines.len() && lines[i][0].indent > suite_indent {
                    let child_indent = lines[i][0].indent;
                    let (next_i, branch_exits) =
                        check_suite_reachability(lines, i, child_indent, out);
                    all_branches_exit &= branch_exits;
                    i = next_i;
                } else {
                    all_branches_exit = false;
                }
            }

            while i < lines.len()
                && lines[i][0].indent == suite_indent
                && lines[i][0].kind == TokKind::Ident
                && lines[i][0].text == "else"
            {
                let else_line = lines[i];
                let is_unconditional_else = else_line.len() >= 2
                    && else_line[1].kind == TokKind::Symbol
                    && else_line[1].text == ":";
                if is_unconditional_else {
                    has_else = true;
                }
                let else_colon = find_top_level_colon_tok(else_line, 1);
                if let Some(ec) = else_colon
                    && ec + 1 < else_line.len()
                {
                    let inline_first = &else_line[ec + 1];
                    let inline_exits = inline_first.kind == TokKind::Ident
                        && matches!(
                            inline_first.text.as_str(),
                            "return" | "break" | "continue" | "panic"
                        );
                    all_branches_exit &= inline_exits;
                    i += 1;
                } else {
                    i += 1;
                    if i < lines.len() && lines[i][0].indent > suite_indent {
                        let child_indent = lines[i][0].indent;
                        let (next_i, branch_exits) =
                            check_suite_reachability(lines, i, child_indent, out);
                        all_branches_exit &= branch_exits;
                        i = next_i;
                    } else {
                        all_branches_exit = false;
                    }
                }
                if has_else {
                    break;
                }
            }

            if has_else && all_branches_exit {
                exited = true;
            }
            continue;
        }

        // Compound `case <expr> of`
        if first.kind == TokKind::Ident && first.text == "case" && line_ends_with_of {
            i += 1;
            if i < lines.len() && lines[i][0].indent > suite_indent {
                let arm_indent = lines[i][0].indent;
                let mut saw_wildcard = false;
                let mut all_arms_exit = true;
                let mut arm_count = 0usize;

                while i < lines.len() && lines[i][0].indent >= arm_indent {
                    if lines[i][0].indent > arm_indent {
                        i += 1;
                        continue;
                    }
                    let arm_line = lines[i];
                    arm_count += 1;
                    if saw_wildcard {
                        out.push(LintDiagnostic {
                            code: "UNREACHABLE_MATCH_ARM",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: arm_line[0].start,
                            end: arm_line.last().map(|t| t.end).unwrap_or(arm_line[0].end),
                            message: "Unreachable `case` arm after catch-all `_` pattern"
                                .to_string(),
                            fix: None,
                        });
                    }
                    let arrow_idx = arm_line
                        .iter()
                        .position(|t| t.kind == TokKind::Symbol && t.text == "=>");
                    if let Some(ap) = arrow_idx {
                        if ap == 1
                            && arm_line[0].kind == TokKind::Ident
                            && arm_line[0].text == "_"
                        {
                            saw_wildcard = true;
                        }
                        if ap + 1 < arm_line.len() {
                            // Inline arm expression/stmt
                            let rhs_first = &arm_line[ap + 1];
                            let inline_exits = rhs_first.kind == TokKind::Ident
                                && matches!(
                                    rhs_first.text.as_str(),
                                    "return" | "break" | "continue" | "panic"
                                );
                            all_arms_exit &= inline_exits;
                            i += 1;
                        } else {
                            // Multi-line arm suite
                            i += 1;
                            if i < lines.len() && lines[i][0].indent > arm_indent {
                                let child_indent = lines[i][0].indent;
                                let (next_i, arm_exits) =
                                    check_suite_reachability(lines, i, child_indent, out);
                                all_arms_exit &= arm_exits;
                                i = next_i;
                            } else {
                                all_arms_exit = false;
                            }
                        }
                    } else {
                        all_arms_exit = false;
                        i += 1;
                    }
                }

                if arm_count > 0 && all_arms_exit {
                    exited = true;
                }
            }
            continue;
        }

        // Other block headers (`for ...:`, `let ... else:`, `do:`, `fork ...:`, `handler ... =>`)
        if line_ends_with_colon
            || line
                .last()
                .is_some_and(|t| t.kind == TokKind::Symbol && t.text == "=>")
        {
            i += 1;
            if i < lines.len() && lines[i][0].indent > suite_indent {
                let child_indent = lines[i][0].indent;
                let (next_i, _) = check_suite_reachability(lines, i, child_indent, out);
                i = next_i;
            }
            continue;
        }

        i += 1;
    }

    (i, exited)
}

fn lint_reachability(tokens: &[Tok], decls: &[ParsedDecl], out: &mut Vec<LintDiagnostic>) {
    let lines = split_token_lines(tokens);
    for decl in decls {
        if decl.kind != "func" && decl.kind != "test" {
            continue;
        }
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .copied()
            .filter(|l| l[0].start >= decl.decl_start && l[0].start < decl.decl_end)
            .collect();
        if decl_lines.len() < 2 {
            continue;
        }
        let header = decl_lines[0];
        let ends_with_arrow = header
            .last()
            .is_some_and(|t| t.kind == TokKind::Symbol && t.text == "=>");
        if !ends_with_arrow {
            continue;
        }
        let body_indent = decl_lines[1][0].indent;
        if body_indent > 0 {
            check_suite_reachability(&decl_lines, 1, body_indent, out);
        }
    }
}

fn is_low_prec_boundary(tok: Option<&Tok>) -> bool {
    match tok {
        None => true,
        Some(t) => {
            t.kind == TokKind::Newline
                || (t.kind == TokKind::Symbol
                    && matches!(
                        t.text.as_str(),
                        "(" | ")" | "," | ":" | "=" | ":=" | "=>" | "[" | "]" | "{" | "}" | "|>"
                    ))
                || (t.kind == TokKind::Ident
                    && matches!(
                        t.text.as_str(),
                        "if" | "then" | "else" | "return" | "and" | "or" | "not" | "break"
                    ))
        }
    }
}

fn is_float_number_lit(tok: &Tok) -> bool {
    tok.kind == TokKind::Number
        && (tok.text.contains('.') || tok.text.ends_with("f32") || tok.text.ends_with("f64"))
}

fn is_float_type_name(name: &str) -> bool {
    matches!(name, "F32" | "F64")
}

fn is_float_collection_type(tokens: &[Tok], start: usize) -> bool {
    let mut i = start;
    if i < tokens.len() && tokens[i].kind == TokKind::Ident && tokens[i].text == "own" {
        i += 1;
    }
    if i >= tokens.len() {
        return false;
    }
    // `#[F32]`, `&[F32]`, `%[F32]`, `~[F32]` (combined or split bracket token)
    let elem_idx = if tokens[i].kind == TokKind::Symbol
        && matches!(tokens[i].text.as_str(), "#[" | "&[" | "%[" | "~[")
    {
        Some(i + 1)
    } else if tokens[i].kind == TokKind::Symbol
        && matches!(tokens[i].text.as_str(), "#" | "&" | "%" | "~")
        && i + 1 < tokens.len()
        && tokens[i + 1].kind == TokKind::Symbol
        && tokens[i + 1].text == "["
    {
        Some(i + 2)
    } else if tokens[i].kind == TokKind::Ident
        && matches!(tokens[i].text.as_str(), "Array" | "View" | "Packed" | "Seq")
    {
        Some(i + 1)
    } else {
        None
    };
    let Some(ei) = elem_idx else {
        return false;
    };
    if ei < tokens.len() && tokens[ei].kind == TokKind::Ident && is_float_type_name(&tokens[ei].text) {
        return true;
    }
    // Fixed array `#[N; F32]`
    if ei + 2 < tokens.len()
        && tokens[ei + 1].kind == TokKind::Symbol
        && tokens[ei + 1].text == ";"
        && tokens[ei + 2].kind == TokKind::Ident
        && is_float_type_name(&tokens[ei + 2].text)
    {
        return true;
    }
    false
}

fn collect_float_vars<'a>(decl_tokens: &'a [Tok]) -> BTreeSet<&'a str> {
    let mut float_vars: BTreeSet<&'a str> = BTreeSet::new();
    let mut float_arrays: BTreeSet<&'a str> = BTreeSet::new();

    // Pass 1: explicit `(x: F32)` / `let x: F32` annotations and float array declarations
    let n = decl_tokens.len();
    for i in 0..n {
        if decl_tokens[i].kind == TokKind::Ident
            && i > 0
            && ((decl_tokens[i - 1].kind == TokKind::Symbol && decl_tokens[i - 1].text == "(")
                || (decl_tokens[i - 1].kind == TokKind::Ident && decl_tokens[i - 1].text == "let"))
            && i + 2 < n
            && decl_tokens[i + 1].kind == TokKind::Symbol
            && decl_tokens[i + 1].text == ":"
        {
            if decl_tokens[i + 2].kind == TokKind::Ident
                && is_float_type_name(&decl_tokens[i + 2].text)
                && (i + 3 >= n
                    || decl_tokens[i + 3].kind != TokKind::Symbol
                    || decl_tokens[i + 3].text != "->")
            {
                float_vars.insert(decl_tokens[i].text.as_str());
            } else if is_float_collection_type(decl_tokens, i + 2) {
                float_arrays.insert(decl_tokens[i].text.as_str());
            }
        }
    }

    // Pass 2: `let` bindings initialized from float literals, float fills, or float array indexing
    let lines = split_token_lines(decl_tokens);
    for line in &lines {
        if line.len() >= 4
            && line[0].kind == TokKind::Ident
            && line[0].text == "let"
            && line[1].kind == TokKind::Ident
            && line[2].kind == TokKind::Symbol
            && line[2].text == "="
        {
            let var = line[1].text.as_str();
            let rhs = &line[3..];
            if rhs.is_empty() {
                continue;
            }
            // `let arr = Array.create n 0.0` or `let arr = @array.fill n 0.0`
            let is_float_fill = ((rhs.len() >= 4
                && rhs[0].kind == TokKind::Ident
                && rhs[0].text == "Array"
                && rhs[1].text == "."
                && rhs[2].text == "create")
                || (rhs.len() >= 5
                    && rhs[0].text == "@"
                    && rhs[1].text == "array"
                    && rhs[2].text == "."
                    && rhs[3].text == "fill"))
                && rhs.last().is_some_and(is_float_number_lit);
            if is_float_fill {
                float_arrays.insert(var);
                continue;
            }
            if is_float_number_lit(&rhs[0])
                || (rhs.len() >= 2 && rhs[0].text == "-" && is_float_number_lit(&rhs[1]))
                || (rhs.len() >= 3
                    && rhs[0].kind == TokKind::Ident
                    && rhs[1].text == "["
                    && float_arrays.contains(rhs[0].text.as_str()))
                || (rhs.len() == 1
                    && rhs[0].kind == TokKind::Ident
                    && float_vars.contains(rhs[0].text.as_str()))
            {
                float_vars.insert(var);
            }
        }
    }

    float_vars
}

// Only a path of names is safe to repeat here. Calls and subscripts can
// observe a different owner. Leave comments and bitwise '&' untouched.
fn whole_view_range(source: &str, tokens: &[Tok], i: usize) -> Option<(usize, usize)> {
    let path = i + 1;
    if tokens.get(path)?.kind != TokKind::Ident || tokens[i].end != tokens[path].start {
        return None;
    }
    if i > 0
        && tokens[i - 1].end == tokens[i].start
        && (tokens[i - 1].kind != TokKind::Symbol
            || matches!(tokens[i - 1].text.as_str(), ")" | "]" | "}"))
        && tokens[i - 1].kind != TokKind::Newline
    {
        return None;
    }
    let mut open = path + 1;
    while tokens.get(open)?.text == "." && tokens.get(open + 1)?.kind == TokKind::Ident {
        open += 2;
    }
    let repeat = open + 3;
    let suffix = repeat + open - path;
    if tokens.get(open)?.text != "["
        || tokens.get(open + 1)?.text != "0"
        || tokens.get(open + 2)?.text != ".."
        || tokens.get(suffix)?.text != "."
        || tokens.get(suffix + 1)?.text != "length"
        || tokens.get(suffix + 2)?.text != "]"
        || !tokens[path..open]
            .iter()
            .zip(&tokens[repeat..suffix])
            .all(|(a, b)| a.text == b.text)
    {
        return None;
    }
    let start = tokens[open].end;
    let end = tokens[suffix + 2].start;
    if source[start..end].contains('/') {
        return None;
    }
    Some((start, end))
}

// Restrict automatic copy removal to literal values and already independent
// copies. A view, even one used only for reading, may need a snapshot.
fn redundant_copy(source: &str, tokens: &[Tok], i: usize) -> Option<usize> {
    let copy = tokens.get(i + 1)?;
    let value = tokens.get(i + 2)?;
    if copy.text != "copy"
        || tokens[i].end != copy.start
        || !source[copy.end..value.start].trim().is_empty()
    {
        return None;
    }
    let scalar = |t: &Tok| t.kind == TokKind::Number || matches!(t.text.as_str(), "true" | "false");
    let end = if scalar(value) {
        i + 3
    } else if value.text == "#[" {
        let close = find_matching_close(tokens, i + 2)?;
        let items = &tokens[i + 3..close];
        if items.is_empty() || !items.iter().all(|t| scalar(t) || t.text == ",") {
            return None;
        }
        close + 1
    } else if value.text == "("
        && tokens.get(i + 3)?.text == "@"
        && tokens.get(i + 4)?.text == "copy"
        && tokens.get(i + 5)?.kind == TokKind::Ident
        && tokens.get(i + 6)?.text == ")"
    {
        i + 7
    } else {
        return None;
    };
    if tokens.get(end).is_some_and(|t| {
        t.kind != TokKind::Newline && !matches!(t.text.as_str(), "," | ")" | "]" | "}")
    }) {
        return None;
    }
    Some(value.start)
}

// A view can outlive its construction. Offer this as an individual
// code action only, never as part of the batch rewrite.
fn copy_for_view(source: &str, line: &[Tok], rest: &[&[Tok]]) -> Option<LintDiagnostic> {
    let [keyword, name, colon, array, ..] = line else {
        return None;
    };
    if keyword.text != "let"
        || name.kind != TokKind::Ident
        || colon.text != ":"
        || array.text != "#["
    {
        return None;
    }
    let eq = find_matching_close(line, 3)? + 1;
    let [assign, sigil, copy, root, dot, field] = line.get(eq..)? else {
        return None;
    };
    if assign.text != "="
        || sigil.text != "@"
        || copy.text != "copy"
        || dot.text != "."
        || root.kind != TokKind::Ident
        || field.kind != TokKind::Ident
        || source[sigil.start..root.start].trim_end() != "@copy"
    {
        return None;
    }
    let mut found = false;
    for row in rest {
        if row[0].indent < keyword.indent {
            break;
        }
        let mut i = 0;
        while i < row.len() {
            if row[i].text == name.text {
                if found || i == 0 || row[i - 1].text != "&" || row[i - 1].end != row[i].start {
                    return None;
                }
                if row.get(i + 1)?.text == "[" && whole_view_range(source, row, i - 1).is_some() {
                    i += 8;
                } else if row.get(i + 1)?.text == "["
                    && row.get(i + 2)?.text == ".."
                    && row.get(i + 3)?.text == "]"
                {
                    i += 4;
                } else {
                    return None;
                }
                found = true;
            } else {
                i += 1;
            }
        }
        if !found && row.iter().any(|t| t.text == ":=") {
            return None;
        }
    }
    found.then(|| LintDiagnostic {
        code: "COPY_FOR_VIEW",
        severity: LintSeverity::Hint,
        tag: None,
        start: sigil.start,
        end: copy.end,
        message: format!(
            "Only a view uses `{}`. Borrow directly if no snapshot is needed.",
            name.text
        ),
        fix: Some(LintFix {
            title: "Borrow the field instead of taking a snapshot".into(),
            edits: vec![LintEdit {
                start: sigil.start,
                end: root.start,
                new_text: String::new(),
            }],
        }),
    })
}

fn lint_simplifications(source: &str, tokens: &[Tok], out: &mut Vec<LintDiagnostic>) {
    for (i, tok) in tokens.iter().enumerate() {
        let (code, start, end, replacement, message) = match tok.text.as_str() {
            "&" => {
                let Some((start, end)) = whole_view_range(source, tokens, i) else {
                    continue;
                };
                (
                    "WHOLE_VIEW",
                    start,
                    end,
                    "..",
                    "Use `[..]` for the whole view",
                )
            }
            "@" => {
                let Some(end) = redundant_copy(source, tokens, i) else {
                    continue;
                };
                (
                    "REDUNDANT_COPY",
                    tok.start,
                    end,
                    "",
                    "Remove the redundant `@copy`",
                )
            }
            _ => continue,
        };
        out.push(LintDiagnostic {
            code,
            severity: LintSeverity::Hint,
            tag: Some(LintTag::Unnecessary),
            start,
            end,
            message: message.into(),
            fix: Some(LintFix {
                title: message.into(),
                edits: vec![LintEdit {
                    start,
                    end,
                    new_text: replacement.into(),
                }],
            }),
        });
    }
}

fn simplify_source(source: &str) -> String {
    let mut fixes = Vec::new();
    lint_simplifications(source, &lex_source(source), &mut fixes);
    let mut result = source.to_owned();
    for fix in fixes.into_iter().rev().filter_map(|d| d.fix) {
        for edit in fix.edits {
            result.replace_range(edit.start..edit.end, &edit.new_text);
        }
    }
    result
}

#[cfg(test)]
mod simplification_tests {
    use super::*;

    #[test]
    fn copied_views_are_reviewed_individually() {
        let src = "func count (own s) =>\n  let rows: #[U32] = @copy s.rows\n  return length (&rows[..])\n";
        let hints = |text: &str| {
            lint_source(text)
                .into_iter()
                .filter(|d| d.code == "COPY_FOR_VIEW")
                .count()
        };
        assert_eq!(hints(src), 1);
        assert_eq!(hints(&src.replace("[..]", "[0..rows.length]")), 1);
        assert_eq!(
            hints(&src.replace("  return", "  s.rows[0] := 1\n  return")),
            0
        );
        assert_eq!(
            hints(&src.replace("  return", "  let other = rows\n  return")),
            0
        );
        assert_eq!(simplify_source(src), src);
    }

    #[test]
    fn simplifies_only_identical_paths_and_disposable_copies() {
        let source = r#"// &xs[0..xs.length]
let example = "&xs[0..xs.length]"
let xs = @copy #[1, 2]
let ys = @copy (@copy xs)
let a = &box.items[0 .. box.items.length]
let b = &xs[0..ys.length]
let c = &xs[1..xs.length]
let d = &xs[0..=xs.length]
let e = &(next ())[0..(next ()).length]
let f = &xs[0.. /* keep */ xs.length]
let g = x&xs[0..xs.length]
let h = @copy box.items
let i = @copy #[box.items]
let j = @copy #[1, 2].reverse
let k = &xs[0..xs.length]
"#;
        let expected = source
            .replace("xs = @copy #[1, 2]", "xs = #[1, 2]")
            .replace("ys = @copy (@copy xs)", "ys = (@copy xs)")
            .replace("box.items[0 .. box.items.length]", "box.items[..]")
            .replace("k = &xs[0..xs.length]", "k = &xs[..]");
        assert_eq!(simplify_source(source), expected);
        assert_eq!(simplify_source(&expected), expected);
    }
}

fn lint_expressions(
    source: &str,
    tokens: &[Tok],
    decls: &[ParsedDecl],
    out: &mut Vec<LintDiagnostic>,
) {
    let decl_float_vars: Vec<(usize, usize, BTreeSet<&str>)> = decls
        .iter()
        .filter(|d| matches!(d.kind.as_str(), "func" | "io" | "test"))
        .map(|d| {
            let start_idx = tokens.partition_point(|t| t.start < d.decl_start);
            let end_idx = tokens.partition_point(|t| t.start < d.decl_end);
            (d.decl_start, d.decl_end, collect_float_vars(&tokens[start_idx..end_idx]))
        })
        .collect();
    let is_known_float_var = |offset: usize, name: &str| -> bool {
        decl_float_vars
            .iter()
            .any(|(s, e, vars)| offset >= *s && offset < *e && vars.contains(name))
    };

    let n = tokens.len();
    let mut i = 0usize;

    while i < n {
        let tok = &tokens[i];

        // 1. Constant condition: `if true:` / `if false:` / `if true then` / `if false then`
        //    (Skip comptime `#if`)
        if tok.kind == TokKind::Ident
            && tok.text == "if"
            && !(i > 0 && tokens[i - 1].kind == TokKind::Symbol && tokens[i - 1].text == "#")
            && i + 2 < n
            && tokens[i + 1].kind == TokKind::Ident
            && matches!(tokens[i + 1].text.as_str(), "true" | "false")
            && ((tokens[i + 2].kind == TokKind::Symbol && tokens[i + 2].text == ":")
                || (tokens[i + 2].kind == TokKind::Ident && tokens[i + 2].text == "then"))
        {
            out.push(LintDiagnostic {
                code: "CONSTANT_CONDITION",
                severity: LintSeverity::Warning,
                tag: None,
                start: tokens[i + 1].start,
                end: tokens[i + 1].end,
                message: format!(
                    "Condition is always `{}` (dead branch)",
                    tokens[i + 1].text
                ),
                fix: None,
            });
        }

        // 2. Redundant boolean comparison: `<ident> == true`, `<ident> == false`,
        //    `<ident> != true`, `<ident> != false`
        if tok.kind == TokKind::Ident
            && !is_keyword_or_builtin_ident(&tok.text)
            && i + 2 < n
            && tokens[i + 1].kind == TokKind::Symbol
            && matches!(tokens[i + 1].text.as_str(), "==" | "!=")
            && tokens[i + 2].kind == TokKind::Ident
            && matches!(tokens[i + 2].text.as_str(), "true" | "false")
            && is_low_prec_boundary(if i > 0 { Some(&tokens[i - 1]) } else { None })
            && is_low_prec_boundary(tokens.get(i + 3))
        {
            let op = tokens[i + 1].text.as_str();
            let lit = tokens[i + 2].text.as_str();
            let simplified = match (op, lit) {
                ("==", "true") | ("!=", "false") => tok.text.clone(),
                _ => format!("not {}", tok.text),
            };
            out.push(LintDiagnostic {
                code: "REDUNDANT_BOOL",
                severity: LintSeverity::Warning,
                tag: None,
                start: tok.start,
                end: tokens[i + 2].end,
                message: format!(
                    "Redundant boolean comparison `{}` — simplify to `{simplified}`",
                    &source[tok.start..tokens[i + 2].end]
                ),
                fix: Some(LintFix {
                    title: format!("Simplify to `{simplified}`"),
                    edits: vec![LintEdit {
                        start: tok.start,
                        end: tokens[i + 2].end,
                        new_text: simplified,
                    }],
                }),
            });
        }

        // 3. Double negation: `not (not <expr>)`
        if tok.kind == TokKind::Ident
            && tok.text == "not"
            && i + 4 < n
            && tokens[i + 1].kind == TokKind::Symbol
            && tokens[i + 1].text == "("
            && tokens[i + 2].kind == TokKind::Ident
            && tokens[i + 2].text == "not"
            && tokens[i + 3].kind == TokKind::Ident
            && !is_keyword_or_builtin_ident(&tokens[i + 3].text)
            && tokens[i + 4].kind == TokKind::Symbol
            && tokens[i + 4].text == ")"
        {
            let inner = tokens[i + 3].text.clone();
            out.push(LintDiagnostic {
                code: "REDUNDANT_BOOL",
                severity: LintSeverity::Warning,
                tag: None,
                start: tok.start,
                end: tokens[i + 4].end,
                message: format!("Redundant double negation — simplify to `{inner}`"),
                fix: Some(LintFix {
                    title: format!("Simplify to `{inner}`"),
                    edits: vec![LintEdit {
                        start: tok.start,
                        end: tokens[i + 4].end,
                        new_text: inner,
                    }],
                }),
            });
        }

        // 4. `if <cond> then true else false` / `if <cond> then false else true`
        if tok.kind == TokKind::Ident
            && tok.text == "if"
            && !(i > 0 && tokens[i - 1].kind == TokKind::Symbol && tokens[i - 1].text == "#")
        {
            // Look for single-line `then ... else ...`
            let mut scan = i + 1;
            let mut then_idx = None;
            let mut else_idx = None;
            while scan < n && tokens[scan].kind != TokKind::Newline {
                if tokens[scan].kind == TokKind::Ident {
                    if tokens[scan].text == "then" && then_idx.is_none() {
                        then_idx = Some(scan);
                    } else if tokens[scan].text == "else" && then_idx.is_some() && else_idx.is_none()
                    {
                        else_idx = Some(scan);
                        break;
                    }
                }
                scan += 1;
            }
            if let (Some(ti), Some(ei)) = (then_idx, else_idx) {
                let cond_start = tokens[i + 1].start;
                let cond_end = tokens[ti - 1].end;
                let then_slice = &tokens[ti + 1..ei];
                // Find end of else branch on the same line (stop at unmatched `)` / `]` / `,`)
                let mut e_end = ei + 1;
                let mut depth = 0i32;
                while e_end < n && tokens[e_end].kind != TokKind::Newline {
                    if tokens[e_end].kind == TokKind::Symbol {
                        match tokens[e_end].text.as_str() {
                            "(" | "[" | "#[" | "%[" | "~[" | "{" => depth += 1,
                            ")" | "]" | "}" => {
                                if depth == 0 {
                                    break;
                                }
                                depth -= 1;
                            }
                            "," if depth == 0 => break,
                            _ => {}
                        }
                    }
                    e_end += 1;
                }
                let else_slice = &tokens[ei + 1..e_end];

                if then_slice.len() == 1
                    && else_slice.len() == 1
                    && then_slice[0].kind == TokKind::Ident
                    && else_slice[0].kind == TokKind::Ident
                {
                    let cond_text = source[cond_start..cond_end].trim();
                    match (then_slice[0].text.as_str(), else_slice[0].text.as_str()) {
                        ("true", "false") => {
                            out.push(LintDiagnostic {
                                code: "REDUNDANT_BOOL",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: tok.start,
                                end: else_slice[0].end,
                                message: format!(
                                    "Redundant `if ... then true else false` — simplify to `{cond_text}`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Simplify to `{cond_text}`"),
                                    edits: vec![LintEdit {
                                        start: tok.start,
                                        end: else_slice[0].end,
                                        new_text: cond_text.to_string(),
                                    }],
                                }),
                            });
                        }
                        ("false", "true") => {
                            let neg = format!("not ({cond_text})");
                            out.push(LintDiagnostic {
                                code: "REDUNDANT_BOOL",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: tok.start,
                                end: else_slice[0].end,
                                message: format!(
                                    "Redundant `if ... then false else true` — simplify to `{neg}`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Simplify to `{neg}`"),
                                    edits: vec![LintEdit {
                                        start: tok.start,
                                        end: else_slice[0].end,
                                        new_text: neg,
                                    }],
                                }),
                            });
                        }
                        _ => {}
                    }
                } else if !then_slice.is_empty()
                    && then_slice.len() == else_slice.len()
                    && then_slice
                        .iter()
                        .zip(else_slice.iter())
                        .all(|(a, b)| a.kind == b.kind && a.text == b.text)
                {
                    out.push(LintDiagnostic {
                        code: "DUPLICATE_BRANCH",
                        severity: LintSeverity::Warning,
                        tag: None,
                        start: tok.start,
                        end: else_slice.last().map(|t| t.end).unwrap_or(tok.end),
                        message: "`if` and `else` branches are identical".to_string(),
                        fix: None,
                    });
                }
            }
        }

        // 5. Self comparison / redundant binary logic: `x == x`, `x < x`, `x > x`,
        //    `x <= x`, `x >= x`, `x and x`, `x or x`
        //    Skip `x == x` on IEEE-754 floats (`F32`/`F64`): Squid prelude has no `is_nan`
        //    and `is_finite` also rejects +/-Inf, so `x == x` is a standard not-NaN guard.
        if tok.kind == TokKind::Ident
            && !is_keyword_or_builtin_ident(&tok.text)
            && i + 2 < n
            && tokens[i + 2].kind == TokKind::Ident
            && tokens[i + 2].text == tok.text
            && ((tokens[i + 1].kind == TokKind::Symbol
                && matches!(tokens[i + 1].text.as_str(), "==" | "<" | ">" | "<=" | ">="))
                || (tokens[i + 1].kind == TokKind::Ident
                    && matches!(tokens[i + 1].text.as_str(), "and" | "or")))
            && !(tokens[i + 1].text == "==" && is_known_float_var(tok.start, &tok.text))
            && is_low_prec_boundary(if i > 0 { Some(&tokens[i - 1]) } else { None })
            && is_low_prec_boundary(tokens.get(i + 3))
        {
            out.push(LintDiagnostic {
                code: "SELF_COMPARISON",
                severity: LintSeverity::Warning,
                tag: None,
                start: tok.start,
                end: tokens[i + 2].end,
                message: format!(
                    "Suspicious self-comparison `{}`",
                    &source[tok.start..tokens[i + 2].end]
                ),
                fix: None,
            });
        }

        // 6. `@hole` reminder hint
        if tok.kind == TokKind::Symbol
            && tok.text == "@"
            && i + 1 < n
            && tokens[i + 1].kind == TokKind::Ident
            && tokens[i + 1].text == "hole"
            && tok.end == tokens[i + 1].start
        {
            out.push(LintDiagnostic {
                code: "TODO_HOLE",
                severity: LintSeverity::Hint,
                tag: None,
                start: tok.start,
                end: tokens[i + 1].end,
                message: "Unfilled typed hole `@hole`".to_string(),
                fix: None,
            });
        }

        // 7. Unnecessary `.copy` on numeric/bool literals (`42.copy`, `true.copy`)
        if matches!(tok.kind, TokKind::Number)
            || (tok.kind == TokKind::Ident && matches!(tok.text.as_str(), "true" | "false"))
        {
            if i + 2 < n
                && tokens[i + 1].kind == TokKind::Symbol
                && tokens[i + 1].text == "."
                && tokens[i + 2].kind == TokKind::Ident
                && tokens[i + 2].text == "copy"
            {
                out.push(LintDiagnostic {
                    code: "UNNECESSARY_COPY",
                    severity: LintSeverity::Warning,
                    tag: Some(LintTag::Unnecessary),
                    start: tokens[i + 1].start,
                    end: tokens[i + 2].end,
                    message: "Unnecessary `.copy` on a copyable scalar literal".to_string(),
                    fix: Some(LintFix {
                        title: "Remove unnecessary `.copy`".to_string(),
                        edits: vec![LintEdit {
                            start: tokens[i + 1].start,
                            end: tokens[i + 2].end,
                            new_text: String::new(),
                        }],
                    }),
                });
            }
        }

        // 8. Pure elementwise comprehension without a vectorization form.
        let preceded_by_spark = i >= 2
            && tokens[i - 2].text == "@"
            && matches!(tokens[i - 1].text.as_str(), "spark" | "par_spark");
        let in_par_reduce = {
            let mut k = i;
            let mut found = false;
            while k > 0 && tokens[k - 1].kind != TokKind::Newline {
                k -= 1;
                if k > 0 && tokens[k].text == "par_reduce" && tokens[k - 1].text == "@" {
                    found = true;
                    break;
                }
            }
            found
        };
        if tok.kind == TokKind::Symbol
            && tok.text == "#["
            && !preceded_by_spark
            && !in_par_reduce
        {
            let mut scan = i + 1;
            let mut depth = 1usize;
            let mut pipe_idx = None;
            let mut close_idx = None;
            while scan < n && tokens[scan].kind != TokKind::Newline {
                if tokens[scan].kind == TokKind::Symbol {
                    match tokens[scan].text.as_str() {
                        "[" | "#[" | "%[" | "~[" | "&[" => depth += 1,
                        "]" => {
                            depth -= 1;
                            if depth == 0 {
                                close_idx = Some(scan);
                                break;
                            }
                        }
                        "|" if depth == 1 && pipe_idx.is_none() => pipe_idx = Some(scan),
                        _ => {}
                    }
                }
                scan += 1;
            }
            if let (Some(pi), Some(ci)) = (pipe_idx, close_idx) {
                let body = &tokens[i + 1..pi];
                let generator = &tokens[pi + 1..ci];
                let has_range_gen = generator
                    .iter()
                    .any(|t| t.kind == TokKind::Symbol && t.text == "<-")
                    && generator
                        .iter()
                        .any(|t| t.kind == TokKind::Symbol && matches!(t.text.as_str(), ".." | "..=" | "..<"))
                    && !generator
                        .iter()
                        .any(|t| t.kind == TokKind::Symbol && t.text == ",");
                let has_arith = body.iter().any(|t| {
                    t.kind == TokKind::Symbol && matches!(t.text.as_str(), "+" | "-" | "*" | "/")
                });
                let has_index = body.iter().any(|t| t.kind == TokKind::Symbol && t.text == "[");
                let has_complex = body.iter().any(|t| {
                    (t.kind == TokKind::Ident
                        && matches!(t.text.as_str(), "case" | "use" | "func" | "if" | "do"))
                        || (t.kind == TokKind::Symbol && matches!(t.text.as_str(), "$" | "#["))
                });
                if has_range_gen && has_arith && has_index && !has_complex {
                    out.push(LintDiagnostic {
                        code: "MISSING_SPARK",
                        severity: LintSeverity::Hint,
                        tag: None,
                        start: tok.start,
                        end: tokens[ci].end,
                        message: "Pure elementwise comprehension can use `@spark #[...]` for SIMD vectorization".to_string(),
                        fix: Some(LintFix {
                            title: "Add `@spark` for SIMD auto-vectorization".to_string(),
                            edits: vec![LintEdit {
                                start: tok.start,
                                end: tok.start,
                                new_text: "@spark ".to_string(),
                            }],
                        }),
                    });
                }
            }
        }

        // 9. Mixed unparenthesized shift (`<<`/`>>`) and additive (`+`/`-`)
        if tok.kind == TokKind::Symbol
            && matches!(tok.text.as_str(), "<<" | ">>")
            && i > 0
            && i + 2 < n
        {
            // Look for an adjacent `+` or `-` directly on the right (`a << b + c`) or left (`a + b << c`)
            let right_add = tokens.get(i + 2).is_some_and(|t| {
                t.kind == TokKind::Symbol
                    && matches!(t.text.as_str(), "+" | "-")
                    && tokens[i + 1].kind != TokKind::Symbol
            });
            let left_add = i >= 2
                && tokens[i - 2].kind == TokKind::Symbol
                && matches!(tokens[i - 2].text.as_str(), "+" | "-")
                && tokens[i - 1].kind != TokKind::Symbol;
            if right_add || left_add {
                let s = if left_add {
                    tokens[i - 3.min(i)].start
                } else {
                    tokens[i - 1].start
                };
                let e = if right_add {
                    tokens.get(i + 3).map(|t| t.end).unwrap_or(tokens[i + 2].end)
                } else {
                    tokens[i + 1].end
                };
                out.push(LintDiagnostic {
                    code: "BITWISE_PRECEDENCE",
                    severity: LintSeverity::Warning,
                    tag: None,
                    start: s,
                    end: e,
                    message: "Mixed shift (`<<`/`>>`) and `+`/`-` without parentheses (`+`/`-` binds tighter than shifts in Squid)".to_string(),
                    fix: None,
                });
            }
        }

        i += 1;
    }
}

fn is_scalar_type_name(s: &str) -> bool {
    matches!(
        s,
        "U8" | "I8" | "U16" | "I16" | "U32" | "I32" | "U64" | "I64" | "F32" | "F64" | "Bool" | "Unit"
    )
}

fn is_value_returning_collection_method(m: &str) -> bool {
    matches!(
        m,
        "push"
            | "pop"
            | "truncate"
            | "reserve"
            | "extend"
            | "extend_view"
            | "insert"
            | "remove"
            | "push_front"
            | "pop_front"
            | "reverse"
            | "copy"
            | "slice"
            | "concat"
            | "split"
    )
}

struct EmptyArray {
    line: usize,
    literal_start: usize,
    reserved: bool,
}

fn loop_capacity_fix(
    source: &str,
    lines: &[&[Tok]],
    array: &EmptyArray,
    range_loops: &[usize],
    push_line: usize,
    name: &str,
) -> Option<LintFix> {
    let declaration = lines[array.line];
    let indent = declaration[0].indent;
    let loop_index = range_loops
        .iter()
        .copied()
        .find(|&index| index > array.line && lines[index][0].indent == indent)?;
    // Reserve once before the outer loop, where the accumulator is in scope.
    // Other references may shadow, rebind, or already reserve the accumulator.
    if lines[array.line + 1..push_line].iter().any(|line| {
        line[0].indent < indent || line.iter().any(|t| t.kind == TokKind::Ident && t.text == name)
    }) {
        return None;
    }

    let header = lines[loop_index];
    let after_for = attached_loop_label_at(header, 0).map_or(1, |(_, after)| after);
    let [index, in_kw, zero, range, bound @ .., colon] = &header[after_for..] else {
        return None;
    };
    if index.kind != TokKind::Ident
        || in_kw.text != "in"
        || !matches!(zero.text.as_str(), "0" | "0u32")
        || !matches!(range.text.as_str(), ".." | "..<")
        || colon.text != ":"
    {
        return None;
    }
    // Read a simple bound again without duplicating a call or moving work out
    // of an inner loop. In a nested loop this is a capacity estimate.
    let is_simple_name = |t: &Tok| t.kind == TokKind::Ident && !is_keyword_or_builtin_ident(&t.text);
    match bound {
        [t] if is_simple_name(t) || t.kind == TokKind::Number => {}
        [receiver, dot, member]
            if is_simple_name(receiver) && dot.text == "." && member.text == "length" => {}
        _ => return None,
    }
    let capacity = &source[bound[0].start..bound.last()?.end];
    if loop_index == array.line + 1 {
        return Some(LintFix {
            title: format!("Initialize `{name}` with `Array.with_capacity {capacity}`"),
            edits: vec![LintEdit {
                start: array.literal_start,
                end: declaration.last()?.end,
                new_text: format!("Array.with_capacity {capacity}"),
            }],
        });
    }

    let header_start = header[0].start;
    let line_start = source[..header_start].rfind('\n').map_or(0, |p| p + 1);
    let indent_text = &source[line_start..header_start];
    let newline = if source[..line_start].ends_with("\r\n") {
        "\r\n"
    } else {
        "\n"
    };
    Some(LintFix {
        title: format!("Reserve `{capacity}` elements for `{name}` before the loop"),
        edits: vec![LintEdit {
            start: header_start,
            end: header_start,
            new_text: format!("{name} := self.reserve {capacity}{newline}{indent_text}"),
        }],
    })
}

fn is_fixed_array_brackets(tokens: &[Tok], open_idx: usize) -> bool {
    let mut depth = 1i32;
    let mut j = open_idx + 1;
    while j < tokens.len() && depth > 0 {
        match tokens[j].text.as_str() {
            "[" | "#[" | "%[" | "~[" | "&[" => depth += 1,
            "]" => depth -= 1,
            ";" if depth == 1 => return true,
            _ => {}
        }
        j += 1;
    }
    false
}

fn annotation_ends_with_fn_arrow(tokens: &[Tok], start: usize) -> bool {
    let mut depth = 0i32;
    for tok in &tokens[start..] {
        if tok.kind == TokKind::Newline {
            break;
        }
        if tok.kind == TokKind::Symbol {
            match tok.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "{" => depth += 1,
                ")" | "]" | "}" => {
                    if depth == 0 {
                        break;
                    }
                    depth -= 1;
                }
                "=" | "=>" | "," if depth == 0 => break,
                "->" if depth == 0 => return true,
                _ => {}
            }
        }
    }
    false
}

fn type_annotation_has_is_empty(
    tokens: &[Tok],
    start: usize,
    types_with_is_empty: &BTreeSet<&str>,
) -> bool {
    let mut i = start;
    if i < tokens.len() && tokens[i].kind == TokKind::Ident && tokens[i].text == "own" {
        i += 1;
    }
    if i >= tokens.len() || annotation_ends_with_fn_arrow(tokens, i) {
        return false;
    }
    // Dynamic collection types: `#[T]`, `%[T]`, `~[T]` (excluding fixed arrays `#[N; T]`)
    if tokens[i].kind == TokKind::Symbol
        && matches!(tokens[i].text.as_str(), "#[" | "%[" | "~[")
    {
        return !is_fixed_array_brackets(tokens, i);
    }
    if tokens[i].kind == TokKind::Symbol
        && matches!(tokens[i].text.as_str(), "#" | "%" | "~")
        && i + 1 < tokens.len()
        && tokens[i + 1].kind == TokKind::Symbol
        && tokens[i + 1].text == "["
    {
        return !is_fixed_array_brackets(tokens, i + 1);
    }
    if tokens[i].kind == TokKind::Ident {
        let mut type_name = tokens[i].text.as_str();
        // Allow module-qualified type names like `map.Map`
        if i + 2 < tokens.len()
            && tokens[i + 1].kind == TokKind::Symbol
            && tokens[i + 1].text == "."
            && tokens[i + 2].kind == TokKind::Ident
        {
            type_name = tokens[i + 2].text.as_str();
        }
        return types_with_is_empty.contains(type_name);
    }
    false
}

fn is_collection_ctor_rhs(
    rhs: &[Tok],
    local_ctors_with_is_empty: &BTreeSet<&str>,
    local_funcs_returning_is_empty: &BTreeSet<&str>,
    has_is_empty_vars: &BTreeSet<&str>,
) -> bool {
    if rhs.is_empty() {
        return false;
    }
    if rhs[0].kind == TokKind::StringLit {
        return true;
    }
    if rhs[0].kind == TokKind::Symbol
        && matches!(rhs[0].text.as_str(), "#[" | "%[" | "~[")
        && !is_fixed_array_brackets(rhs, 0)
    {
        return true;
    }
    if rhs[0].kind == TokKind::Symbol
        && matches!(rhs[0].text.as_str(), "#" | "%" | "~")
        && rhs.len() >= 2
        && rhs[1].kind == TokKind::Symbol
        && rhs[1].text == "["
        && !is_fixed_array_brackets(rhs, 1)
    {
        return true;
    }
    if rhs[0].kind == TokKind::Ident && rhs[0].text == "collect" {
        return true;
    }
    if rhs[0].kind == TokKind::Symbol && rhs[0].text == "@" && rhs.len() >= 2 {
        if matches!(rhs[1].text.as_str(), "spark" | "par_spark") {
            return true;
        }
        if rhs.len() >= 4
            && rhs[2].text == "."
            && ((rhs[1].text == "array"
                && matches!(rhs[3].text.as_str(), "fill" | "generate" | "slice" | "concat"))
                || (rhs[1].text == "storage"
                    && matches!(
                        rhs[3].text.as_str(),
                        "with_capacity" | "repeat" | "ramp" | "from_frozen"
                    )))
        {
            return true;
        }
    }
    if rhs[0].kind == TokKind::Symbol
        && rhs[0].text == "$"
        && rhs.len() >= 2
        && rhs[1].kind == TokKind::Ident
        && local_ctors_with_is_empty.contains(rhs[1].text.as_str())
    {
        return true;
    }
    if rhs[0].kind == TokKind::Ident {
        if rhs.len() >= 3
            && rhs[1].kind == TokKind::Symbol
            && rhs[1].text == "."
            && rhs[2].kind == TokKind::Ident
            && matches!(rhs[0].text.as_str(), "Array" | "Packed" | "Seq" | "String")
            && matches!(
                rhs[2].text.as_str(),
                "create"
                    | "with_capacity"
                    | "empty"
                    | "concat"
                    | "slice"
                    | "copy"
                    | "clone"
                    | "map"
                    | "filter"
                    | "push"
                    | "extend"
                    | "extend_view"
                    | "extend_packed"
                    | "extend_seq"
                    | "reserve"
                    | "truncate"
                    | "repeat"
                    | "ramp"
                    | "reverse"
                    | "from_array"
                    | "from_packed"
                    | "from_seq"
                    | "from_frozen_array"
                    | "from_bytes"
                    | "from_chars"
                    | "to_array"
                    | "to_packed"
                    | "to_seq"
            )
        {
            return true;
        }
        if (rhs.len() == 1
            || (rhs.len() == 3
                && rhs[1].text == "."
                && matches!(rhs[2].text.as_str(), "copy" | "clone")))
            && has_is_empty_vars.contains(rhs[0].text.as_str())
        {
            return true;
        }
        if local_funcs_returning_is_empty.contains(rhs[0].text.as_str())
            && !rhs.get(1).is_some_and(|t| matches!(t.text.as_str(), "." | "["))
        {
            return true;
        }
    }
    false
}

fn lint_statements_and_idioms(
    source: &str,
    tokens: &[Tok],
    imports: &[ParsedImport],
    decls: &[ParsedDecl],
    out: &mut Vec<LintDiagnostic>,
) {
    let lines = split_token_lines(tokens);
    let mut imported_namespaces: BTreeSet<&str> = BTreeSet::new();
    for imp in imports {
        if let ImportKind::Namespace { alias } = &imp.kind {
            imported_namespaces.insert(alias.as_str());
        }
    }

    // Build positive set of types known to define `.is_empty`.
    let mut types_with_is_empty: BTreeSet<&str> = [
        "Array",
        "Packed",
        "Seq",
        "Text",
        "String",
        "Range",
        "Map",
        "U32Map",
        "U64Map",
        "Set",
        "Deque",
        "Heap",
        "PriorityQueue",
        "StringBuilder",
    ]
    .into_iter()
    .collect();
    for d in decls {
        if (d.kind == "func" || d.kind == "const")
            && let Some(owner) = d.name.strip_suffix(".is_empty")
        {
            types_with_is_empty.insert(owner);
        }
    }
    for d in decls {
        if d.kind == "type" {
            let decl_src = &source[d.decl_start..d.decl_end];
            if decl_src.contains("is_empty:") || decl_src.contains("is_empty :") {
                types_with_is_empty.insert(d.name.as_str());
            } else if d.constructors.is_empty() {
                // Type alias: `type Alias = #[T]` / `type Alias = Text`
                let start_idx = tokens.partition_point(|t| t.start < d.decl_start);
                let end_idx = tokens.partition_point(|t| t.start < d.decl_end);
                let dt = &tokens[start_idx..end_idx];
                if let Some(eq_idx) = dt.iter().position(|t| t.kind == TokKind::Symbol && t.text == "=")
                    && type_annotation_has_is_empty(dt, eq_idx + 1, &types_with_is_empty)
                {
                    types_with_is_empty.insert(d.name.as_str());
                }
            }
        }
    }
    let mut local_ctors_with_is_empty: BTreeSet<&str> = BTreeSet::new();
    for d in decls {
        if d.kind == "type" && types_with_is_empty.contains(d.name.as_str()) {
            for c in &d.constructors {
                local_ctors_with_is_empty.insert(c.name.as_str());
            }
        }
    }

    // Collect local functions whose explicit return type has `.is_empty`, and module-level consts/lets.
    let mut local_funcs_returning_is_empty: BTreeSet<&str> = BTreeSet::new();
    let mut module_is_empty_consts: BTreeSet<&str> = BTreeSet::new();
    for d in decls {
        let start_idx = tokens.partition_point(|t| t.start < d.decl_start);
        let end_idx = tokens.partition_point(|t| t.start < d.decl_end);
        let dt = &tokens[start_idx..end_idx];
        if d.kind == "func" {
            if let Some(arrow_pos) = dt
                .iter()
                .position(|t| t.kind == TokKind::Symbol && t.text == "=>")
            {
                let mut depth = 0i32;
                let mut ret_colon = None;
                for (ti, tok) in dt[..arrow_pos].iter().enumerate() {
                    if tok.kind == TokKind::Symbol {
                        match tok.text.as_str() {
                            "(" | "[" | "#[" | "%[" | "~[" | "&[" | "{" => depth += 1,
                            ")" | "]" | "}" => depth = (depth - 1).max(0),
                            ":" if depth == 0 => ret_colon = Some(ti),
                            _ => {}
                        }
                    }
                }
                if let Some(ci) = ret_colon
                    && type_annotation_has_is_empty(dt, ci + 1, &types_with_is_empty)
                {
                    local_funcs_returning_is_empty.insert(d.name.as_str());
                }
            }
        } else if matches!(d.kind.as_str(), "const" | "let") {
            if let Some(ci) = dt
                .iter()
                .position(|t| t.kind == TokKind::Symbol && t.text == ":")
                && type_annotation_has_is_empty(dt, ci + 1, &types_with_is_empty)
            {
                module_is_empty_consts.insert(d.name.as_str());
            }
        }
    }

    for decl in decls {
        if decl.kind != "func" && decl.kind != "test" {
            continue;
        }
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .copied()
            .filter(|l| l[0].start >= decl.decl_start && l[0].start < decl.decl_end)
            .collect();
        if decl_lines.is_empty() {
            continue;
        }
        let is_is_empty_fn = decl.name == "is_empty" || decl.name.ends_with(".is_empty");

        // Track explicitly scalar-typed bindings in this function for `UNNECESSARY_COPY`
        let mut scalar_vars: BTreeSet<String> = BTreeSet::new();
        // Positive-evidence set: bindings statically known to have `.is_empty`
        let mut has_is_empty_vars: BTreeSet<&str> = module_is_empty_consts.clone();
        // Track `let arr = #[]` declarations for `LOOP_PUSH_WITHOUT_CAPACITY`
        let mut empty_arrays: BTreeMap<&str, EmptyArray> = BTreeMap::new();

        if let Some((owner, _)) = decl.name.split_once('.')
            && types_with_is_empty.contains(owner)
        {
            has_is_empty_vars.insert("self");
        }

        // Scan header and any nested curried `func (x: T)` parameter annotations
        for (li, line) in decl_lines.iter().enumerate() {
            for idx in 0..line.len() {
                if line[idx].kind == TokKind::Ident
                    && idx > 0
                    && line[idx - 1].kind == TokKind::Symbol
                    && line[idx - 1].text == "("
                    && idx + 2 < line.len()
                    && line[idx + 1].kind == TokKind::Symbol
                    && line[idx + 1].text == ":"
                {
                    if li == 0
                        && line[idx + 2].kind == TokKind::Ident
                        && is_scalar_type_name(&line[idx + 2].text)
                        && (idx + 3 >= line.len()
                            || line[idx + 3].kind != TokKind::Symbol
                            || line[idx + 3].text != "->")
                    {
                        scalar_vars.insert(line[idx].text.clone());
                    }
                    if type_annotation_has_is_empty(line, idx + 2, &types_with_is_empty) {
                        has_is_empty_vars.insert(line[idx].text.as_str());
                    }
                }
            }
        }

        // Scan body `let` bindings for positively known `.is_empty` types
        for line in &decl_lines[1..] {
            if line.len() >= 4
                && line[0].kind == TokKind::Ident
                && line[0].text == "let"
                && line[1].kind == TokKind::Ident
            {
                let var = line[1].text.as_str();
                if line[2].kind == TokKind::Symbol && line[2].text == ":" {
                    if type_annotation_has_is_empty(line, 3, &types_with_is_empty) {
                        has_is_empty_vars.insert(var);
                    } else {
                        has_is_empty_vars.remove(var);
                    }
                } else if line[2].kind == TokKind::Symbol && line[2].text == "=" {
                    if is_collection_ctor_rhs(
                        &line[3..],
                        &local_ctors_with_is_empty,
                        &local_funcs_returning_is_empty,
                        &has_is_empty_vars,
                    ) {
                        has_is_empty_vars.insert(var);
                    } else {
                        has_is_empty_vars.remove(var);
                    }
                }
            }
        }

        // Check `INEFFICIENT_LENGTH_CHECK` across all lines of this decl (unless defining `is_empty`)
        if !is_is_empty_fn {
            for line in &decl_lines {
                let ln = line.len();
                for k in 0..ln {
                    if line[k].kind == TokKind::Ident
                        && !is_keyword_or_builtin_ident(&line[k].text)
                        && has_is_empty_vars.contains(line[k].text.as_str())
                        && k + 4 < ln
                        && line[k + 1].kind == TokKind::Symbol
                        && line[k + 1].text == "."
                        && line[k + 2].kind == TokKind::Ident
                        && line[k + 2].text == "length"
                        && line[k + 3].kind == TokKind::Symbol
                        && matches!(line[k + 3].text.as_str(), "==" | "!=" | ">")
                        && line[k + 4].kind == TokKind::Number
                        && line[k + 4].text == "0"
                        && is_low_prec_boundary(if k > 0 { Some(&line[k - 1]) } else { None })
                        && is_low_prec_boundary(line.get(k + 5))
                    {
                        let var = &line[k].text;
                        let op = line[k + 3].text.as_str();
                        let replacement = if op == "==" {
                            format!("{var}.is_empty")
                        } else {
                            format!("not {var}.is_empty")
                        };
                        let s = line[k].start;
                        let e = line[k + 4].end;
                        out.push(LintDiagnostic {
                            code: "INEFFICIENT_LENGTH_CHECK",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: s,
                            end: e,
                            message: format!(
                                "Length comparison `{}` can be written as `{replacement}`",
                                &source[s..e]
                            ),
                            fix: Some(LintFix {
                                title: format!("Replace with `{replacement}`"),
                                edits: vec![LintEdit {
                                    start: s,
                                    end: e,
                                    new_text: replacement,
                                }],
                            }),
                        });
                    }
                }
            }
        }

        let is_block_body = decl_lines.len() >= 2
            && decl_lines[0]
                .last()
                .is_some_and(|t| t.kind == TokKind::Symbol && t.text == "=>");
        if !is_block_body {
            continue;
        }

        let mut delim_depth: i32 = 0;
        let mut range_loops: Vec<usize> = Vec::new();

        for li in 1..decl_lines.len() {
            let line = decl_lines[li];
            let indent = line[0].indent;
            let starts_with_close = line[0].kind == TokKind::Symbol
                && matches!(line[0].text.as_str(), "}" | ")" | "]");
            let delta = line_delim_delta(line);

            if delim_depth > 0 || starts_with_close {
                delim_depth = (delim_depth + delta).max(0);
                continue;
            }
            delim_depth = (delim_depth + delta).max(0);

            while range_loops
                .last()
                .is_some_and(|&index| indent <= decl_lines[index][0].indent)
            {
                range_loops.pop();
            }

            // Track `let x: Scalar = ...` and `let arr[: #[T]] = #[]`
            if line[0].kind == TokKind::Ident && line[0].text == "let" {
                if line.len() >= 4
                    && line[1].kind == TokKind::Ident
                    && line[2].kind == TokKind::Symbol
                    && line[2].text == ":"
                    && line[3].kind == TokKind::Ident
                    && is_scalar_type_name(&line[3].text)
                {
                    scalar_vars.insert(line[1].text.clone());
                }
                if let Some(eq_idx) = line
                    .iter()
                    .position(|t| t.kind == TokKind::Symbol && t.text == "=")
                    && line[1].kind == TokKind::Ident
                    && eq_idx + 2 < line.len()
                    && line[eq_idx + 1].kind == TokKind::Symbol
                    && line[eq_idx + 1].text == "#["
                    && line[eq_idx + 2].kind == TokKind::Symbol
                    && line[eq_idx + 2].text == "]"
                    && eq_idx + 3 == line.len()
                {
                    empty_arrays.insert(
                        line[1].text.as_str(),
                        EmptyArray {
                            line: li,
                            literal_start: line[eq_idx + 1].start,
                            reserved: false,
                        },
                    );
                }
            }

            // Track `.reserve` on empty arrays
            for k in 0..line.len() {
                if line[k].kind == TokKind::Ident
                    && let Some(entry) = empty_arrays.get_mut(line[k].text.as_str())
                    && line
                        .iter()
                        .any(|t| t.kind == TokKind::Ident && t.text == "reserve")
                {
                    entry.reserved = true;
                }
            }

            // Track `for i in a..b:` range loops
            if line[0].kind == TokKind::Ident
                && line[0].text == "for"
                && line.iter().any(|t| {
                    t.kind == TokKind::Symbol && matches!(t.text.as_str(), ".." | "..=" | "..<")
                })
                && line
                    .last()
                    .is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
            {
                range_loops.push(li);
            }

            // `LOOP_PUSH_WITHOUT_CAPACITY`: pushing to an empty `#[]` inside a counted range loop
            if !range_loops.is_empty() {
                let pushed_var = if line.len() >= 5
                    && line[0].kind == TokKind::Ident
                    && line[1].kind == TokKind::Symbol
                    && line[1].text == ":="
                    && line[2].kind == TokKind::Ident
                    && line[2].text == "self"
                    && line[3].kind == TokKind::Symbol
                    && line[3].text == "."
                    && line[4].kind == TokKind::Ident
                    && line[4].text == "push"
                {
                    Some(line[0].text.as_str())
                } else if line.len() >= 5
                    && line[0].kind == TokKind::Symbol
                    && line[0].text == "@"
                    && line[1].kind == TokKind::Ident
                    && line[1].text == "storage"
                    && line[3].kind == TokKind::Ident
                    && line[3].text == "push"
                    && line[4].kind == TokKind::Ident
                {
                    Some(line[4].text.as_str())
                } else {
                    None
                };
                if let Some(arr_name) = pushed_var
                    && let Some(array) = empty_arrays.get_mut(arr_name)
                    && !array.reserved
                {
                    array.reserved = true; // emit once per array
                    let declaration = decl_lines[array.line];
                    out.push(LintDiagnostic {
                        code: "LOOP_PUSH_WITHOUT_CAPACITY",
                        severity: LintSeverity::Hint,
                        tag: None,
                        start: declaration[0].start,
                        end: declaration.last().unwrap().end,
                        message: format!(
                            "`{arr_name}` is initialized as `#[]` and pushed inside a range loop — consider `Array.with_capacity` or `.reserve`"
                        ),
                        fix: loop_capacity_fix(
                            source, &decl_lines, array, &range_loops, li, arr_name,
                        ),
                    });
                }
            }

            // `UNNECESSARY_COPY` on known scalar-typed locals (`x.copy`)
            for k in 0..line.len() {
                if line[k].kind == TokKind::Ident
                    && scalar_vars.contains(&line[k].text)
                    && k + 2 < line.len()
                    && line[k + 1].kind == TokKind::Symbol
                    && line[k + 1].text == "."
                    && line[k + 2].kind == TokKind::Ident
                    && line[k + 2].text == "copy"
                {
                    out.push(LintDiagnostic {
                        code: "UNNECESSARY_COPY",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: line[k + 1].start,
                        end: line[k + 2].end,
                        message: format!(
                            "Unnecessary `.copy` on scalar `{}`",
                            line[k].text
                        ),
                        fix: Some(LintFix {
                            title: "Remove unnecessary `.copy`".to_string(),
                            edits: vec![LintEdit {
                                start: line[k + 1].start,
                                end: line[k + 2].end,
                                new_text: String::new(),
                            }],
                        }),
                    });
                }
            }

            // `DISCARDED_RESULT`: standalone `xs.push v` (or `.pop`, `.truncate`, etc.) without `:=` or `return`
            // Skip imported module namespaces (`array.concat ...`), single-expression function bodies
            // (`func f x =>\n  xs.concat ys`), and lines continuing a trailing `return`.
            let is_single_expr_body = li == 1 && decl_lines.len() == 2;
            let prev_ends_with_return = decl_lines[li - 1]
                .last()
                .is_some_and(|t| t.kind == TokKind::Ident && t.text == "return");
            if line.len() >= 3
                && line[0].kind == TokKind::Ident
                && !is_keyword_or_builtin_ident(&line[0].text)
                && !imported_namespaces.contains(line[0].text.as_str())
                && !is_single_expr_body
                && !prev_ends_with_return
                && line[1].kind == TokKind::Symbol
                && line[1].text == "."
                && line[2].kind == TokKind::Ident
                && is_value_returning_collection_method(&line[2].text)
                && !line.iter().any(|t| t.kind == TokKind::Symbol && t.text == ":=")
            {
                let var = &line[0].text;
                let method = &line[2].text;
                let stmt_start = line[0].start;
                let stmt_end = line.last().unwrap().end;
                let rest = &source[line[1].start..stmt_end];
                let replacement = format!("{var} := self{rest}");
                out.push(LintDiagnostic {
                    code: "DISCARDED_RESULT",
                    severity: LintSeverity::Warning,
                    tag: None,
                    start: stmt_start,
                    end: stmt_end,
                    message: format!(
                        "Result of `{var}.{method}` is discarded; Squid values are immutable unless rebound (`{replacement}`)"
                    ),
                    fix: Some(LintFix {
                        title: format!("Rebind with `{var} := self.{method} ...`"),
                        edits: vec![LintEdit {
                            start: stmt_start,
                            end: stmt_end,
                            new_text: replacement,
                        }],
                    }),
                });
            }

            // `REDUNDANT_SELF_REBIND`: `x := self` or `x := x`
            if line.len() == 3
                && line[0].kind == TokKind::Ident
                && line[1].kind == TokKind::Symbol
                && line[1].text == ":="
                && line[2].kind == TokKind::Ident
                && (line[2].text == "self" || line[2].text == line[0].text)
            {
                let line_start = source[..line[0].start]
                    .rfind('\n')
                    .map(|p| p + 1)
                    .unwrap_or(0);
                let line_end = line_end_after(source, line[2].end);
                out.push(LintDiagnostic {
                    code: "REDUNDANT_SELF_REBIND",
                    severity: LintSeverity::Warning,
                    tag: Some(LintTag::Unnecessary),
                    start: line[0].start,
                    end: line[2].end,
                    message: format!(
                        "Redundant no-op rebinding `{}`",
                        &source[line[0].start..line[2].end]
                    ),
                    fix: Some(LintFix {
                        title: "Remove redundant rebinding".to_string(),
                        edits: vec![LintEdit {
                            start: line_start,
                            end: line_end,
                            new_text: String::new(),
                        }],
                    }),
                });
            }

            // `DEAD_ASSIGNMENT`: `x := expr1` immediately overwritten by `x := expr2` (without reading `x`/`self`)
            if line.len() >= 3
                && line[0].kind == TokKind::Ident
                && line[1].kind == TokKind::Symbol
                && line[1].text == ":="
                && li + 1 < decl_lines.len()
            {
                let next = decl_lines[li + 1];
                if next[0].indent == indent
                    && next.len() >= 3
                    && next[0].kind == TokKind::Ident
                    && next[0].text == line[0].text
                    && next[1].kind == TokKind::Symbol
                    && next[1].text == ":="
                {
                    let mut reads_prev = next[2..].iter().any(|t| {
                        t.kind == TokKind::Ident
                            && (t.text == line[0].text || t.text == "self")
                    });
                    if !reads_prev {
                        // Also inspect multi-line RHS continuations (e.g. `out := append #[\n  ...\n] self`)
                        let mut next_depth = line_delim_delta(next).max(0);
                        let mut k = li + 2;
                        while k < decl_lines.len()
                            && (next_depth > 0 || decl_lines[k][0].indent > indent)
                        {
                            let cl = decl_lines[k];
                            if cl.iter().any(|t| {
                                t.kind == TokKind::Ident
                                    && (t.text == line[0].text || t.text == "self")
                            }) {
                                reads_prev = true;
                                break;
                            }
                            next_depth = (next_depth + line_delim_delta(cl)).max(0);
                            k += 1;
                        }
                    }
                    if !reads_prev {
                        out.push(LintDiagnostic {
                            code: "DEAD_ASSIGNMENT",
                            severity: LintSeverity::Warning,
                            tag: Some(LintTag::Unnecessary),
                            start: line[0].start,
                            end: line.last().unwrap().end,
                            message: format!(
                                "Value assigned to `{}` is immediately overwritten before being read",
                                line[0].text
                            ),
                            fix: None,
                        });
                    }
                }
            }

            // `COLLAPSIBLE_IF`: `if a:` whose sole body statement is `if b:` (and neither has `else:`)
            if line[0].kind == TokKind::Ident
                && line[0].text == "if"
                && !(line.len() > 1 && line[1].kind == TokKind::Ident && line[1].text == "let")
                && line
                    .last()
                    .is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
                && li + 1 < decl_lines.len()
            {
                let inner = decl_lines[li + 1];
                let inner_indent = inner[0].indent;
                if inner_indent > indent
                    && inner[0].kind == TokKind::Ident
                    && inner[0].text == "if"
                    && !(inner.len() > 1
                        && inner[1].kind == TokKind::Ident
                        && inner[1].text == "let")
                    && inner
                        .last()
                        .is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
                {
                    // Find end of outer `if` body and ensure no other statements at `inner_indent`
                    // and no `else` for either outer or inner `if`
                    let mut scan = li + 2;
                    let mut sole_stmt = true;
                    let mut body_end_idx = scan;
                    while scan < decl_lines.len() && decl_lines[scan][0].indent > indent {
                        if decl_lines[scan][0].indent == inner_indent {
                            sole_stmt = false;
                            break;
                        }
                        scan += 1;
                        body_end_idx = scan;
                    }
                    let outer_has_else = scan < decl_lines.len()
                        && decl_lines[scan][0].indent == indent
                        && decl_lines[scan][0].kind == TokKind::Ident
                        && decl_lines[scan][0].text == "else";
                    if sole_stmt && !outer_has_else && body_end_idx > li + 2 {
                        let c1 = source[line[1].start..line[line.len() - 2].end].trim();
                        let c2 = source[inner[1].start..inner[inner.len() - 2].end].trim();
                        let combined_cond = if c1.contains(" or ") || c2.contains(" or ") {
                            format!("({c1}) and ({c2})")
                        } else {
                            format!("{c1} and {c2}")
                        };
                        let outer_line_start = source[..line[0].start]
                            .rfind('\n')
                            .map(|p| p + 1)
                            .unwrap_or(0);
                        let body_end_byte =
                            line_end_after(source, decl_lines[body_end_idx - 1].last().unwrap().end);
                        let inner_body_start = source[..decl_lines[li + 2][0].start]
                            .rfind('\n')
                            .map(|p| p + 1)
                            .unwrap_or(0);
                        let dedent = inner_indent.saturating_sub(indent);
                        let mut new_block = format!(
                            "{}if {combined_cond}:\n",
                            " ".repeat(indent)
                        );
                        for raw in source[inner_body_start..body_end_byte].split_inclusive('\n') {
                            let stripped = raw
                                .strip_prefix(&" ".repeat(dedent))
                                .unwrap_or(raw);
                            new_block.push_str(stripped);
                        }
                        out.push(LintDiagnostic {
                            code: "COLLAPSIBLE_IF",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[0].start,
                            end: inner.last().unwrap().end,
                            message: format!(
                                "Nested `if` can be collapsed into `if {combined_cond}:`"
                            ),
                            fix: Some(LintFix {
                                title: format!("Collapse into `if {combined_cond}:`"),
                                edits: vec![LintEdit {
                                    start: outer_line_start,
                                    end: body_end_byte,
                                    new_text: new_block,
                                }],
                            }),
                        });
                    }
                }
            }

            // `UNNECESSARY_ELSE_AFTER_RETURN`: `if ...:` whose body ends with unconditional exit followed by `else:`
            if line[0].kind == TokKind::Ident
                && line[0].text == "if"
                && line
                    .last()
                    .is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
                && li + 1 < decl_lines.len()
                && decl_lines[li + 1][0].indent > indent
            {
                let child_indent = decl_lines[li + 1][0].indent;
                let mut scan = li + 1;
                let mut last_at_child: Option<&[Tok]> = None;
                while scan < decl_lines.len() && decl_lines[scan][0].indent > indent {
                    if decl_lines[scan][0].indent == child_indent {
                        last_at_child = Some(decl_lines[scan]);
                    }
                    scan += 1;
                }
                let then_exits = last_at_child.is_some_and(|l| {
                    l[0].kind == TokKind::Ident
                        && matches!(l[0].text.as_str(), "return" | "break" | "continue" | "panic")
                });
                if then_exits
                    && scan < decl_lines.len()
                    && decl_lines[scan][0].indent == indent
                    && decl_lines[scan].len() == 2
                    && decl_lines[scan][0].kind == TokKind::Ident
                    && decl_lines[scan][0].text == "else"
                    && decl_lines[scan][1].kind == TokKind::Symbol
                    && decl_lines[scan][1].text == ":"
                    && scan + 1 < decl_lines.len()
                    && decl_lines[scan + 1][0].indent > indent
                {
                    let else_line = decl_lines[scan];
                    let else_child_indent = decl_lines[scan + 1][0].indent;
                    let mut else_end = scan + 1;
                    while else_end < decl_lines.len() && decl_lines[else_end][0].indent > indent {
                        else_end += 1;
                    }
                    let else_line_start = source[..else_line[0].start]
                        .rfind('\n')
                        .map(|p| p + 1)
                        .unwrap_or(0);
                    let else_body_start = source[..decl_lines[scan + 1][0].start]
                        .rfind('\n')
                        .map(|p| p + 1)
                        .unwrap_or(0);
                    let else_body_end =
                        line_end_after(source, decl_lines[else_end - 1].last().unwrap().end);
                    let dedent = else_child_indent.saturating_sub(indent);
                    let mut flattened = String::new();
                    for raw in source[else_body_start..else_body_end].split_inclusive('\n') {
                        let stripped = raw.strip_prefix(&" ".repeat(dedent)).unwrap_or(raw);
                        flattened.push_str(stripped);
                    }
                    out.push(LintDiagnostic {
                        code: "UNNECESSARY_ELSE_AFTER_RETURN",
                        severity: LintSeverity::Hint,
                        tag: None,
                        start: else_line[0].start,
                        end: else_line[1].end,
                        message: "Unnecessary `else:` after early exit; flatten to reduce nesting".to_string(),
                        fix: Some(LintFix {
                            title: "Remove unnecessary `else:` and flatten branch".to_string(),
                            edits: vec![LintEdit {
                                start: else_line_start,
                                end: else_body_end,
                                new_text: flattened,
                            }],
                        }),
                    });
                }
            }

            // `DUPLICATE_MATCH_ARM`: duplicate identical pattern arms in the same `case ... of`
            if line[0].kind == TokKind::Ident
                && line[0].text == "case"
                && line
                    .last()
                    .is_some_and(|t| t.kind == TokKind::Ident && t.text == "of")
                && li + 1 < decl_lines.len()
                && decl_lines[li + 1][0].indent > indent
            {
                let arm_indent = decl_lines[li + 1][0].indent;
                let mut seen_arms: BTreeSet<String> = BTreeSet::new();
                let mut scan = li + 1;
                while scan < decl_lines.len() && decl_lines[scan][0].indent >= arm_indent {
                    if decl_lines[scan][0].indent == arm_indent {
                        let arm = decl_lines[scan];
                        if let Some(ap) = arm
                            .iter()
                            .position(|t| t.kind == TokKind::Symbol && t.text == "=>")
                        {
                            let pat_slice = &arm[..ap];
                            let has_guard = pat_slice
                                .iter()
                                .any(|t| t.kind == TokKind::Ident && t.text == "if");
                            if !has_guard && !pat_slice.is_empty() {
                                let norm: String = pat_slice
                                    .iter()
                                    .map(|t| t.text.as_str())
                                    .collect::<Vec<_>>()
                                    .join(" ");
                                if !seen_arms.insert(norm) {
                                    out.push(LintDiagnostic {
                                        code: "DUPLICATE_MATCH_ARM",
                                        severity: LintSeverity::Warning,
                                        tag: Some(LintTag::Unnecessary),
                                        start: pat_slice[0].start,
                                        end: pat_slice.last().unwrap().end,
                                        message: "Duplicate pattern arm in `case` expression".to_string(),
                                        fix: None,
                                    });
                                }
                            }
                        }
                    }
                    scan += 1;
                }
            }
        }
    }
}

fn is_int_zero_lit(tok: &Tok) -> bool {
    tok.kind == TokKind::Number
        && matches!(
            tok.text.as_str(),
            "0" | "0u8" | "0u32" | "0u64" | "0i32" | "0i64" | "0x0"
        )
}

fn is_int_one_lit(tok: &Tok) -> bool {
    tok.kind == TokKind::Number
        && matches!(
            tok.text.as_str(),
            "1" | "1u8" | "1u32" | "1u64" | "1i32" | "1i64" | "0x1"
        )
}

fn find_matching_close(line: &[Tok], open_idx: usize) -> Option<usize> {
    let open = line.get(open_idx)?.text.as_str();
    let is_bracket = matches!(open, "[" | "#[" | "%[" | "~[" | "&[");
    let close = if open == "(" {
        ")"
    } else if is_bracket {
        "]"
    } else if open == "{" {
        "}"
    } else {
        return None;
    };
    let mut depth = 0usize;
    for (i, t) in line.iter().enumerate().skip(open_idx) {
        if t.kind == TokKind::Symbol {
            let is_open = if is_bracket {
                matches!(t.text.as_str(), "[" | "#[" | "%[" | "~[" | "&[")
            } else {
                t.text == open
            };
            if is_open {
                depth += 1;
            } else if t.text == close {
                depth -= 1;
                if depth == 0 {
                    return Some(i);
                }
            }
        }
    }
    None
}

fn single_array_lit_inner<'a>(
    source: &'a str,
    line: &[Tok],
    open_idx: usize,
) -> Option<(&'a str, usize)> {
    // Matches `#[ <single expr> ]` where `line[open_idx]` is `"#["` (or `"#"` + `"["`)
    let (inner_start, close) = if open_idx + 1 < line.len()
        && line[open_idx].kind == TokKind::Symbol
        && line[open_idx].text == "#["
    {
        (open_idx + 1, find_matching_close(line, open_idx)?)
    } else if open_idx + 2 < line.len()
        && line[open_idx].kind == TokKind::Symbol
        && line[open_idx].text == "#"
        && line[open_idx + 1].kind == TokKind::Symbol
        && line[open_idx + 1].text == "["
    {
        (open_idx + 2, find_matching_close(line, open_idx + 1)?)
    } else {
        return None;
    };
    if close <= inner_start {
        return None;
    }
    let inner = &line[inner_start..close];
    let mut depth = 0usize;
    for t in inner {
        if t.kind == TokKind::Symbol {
            match t.text.as_str() {
                "(" | "[" | "#[" | "%[" | "~[" | "&[" | "{" => depth += 1,
                ")" | "]" | "}" => depth = depth.saturating_sub(1),
                "," | "|" | "..." | ";" if depth == 0 => return None,
                _ => {}
            }
        }
    }
    let text = source[inner[0].start..inner.last()?.end].trim();
    if text.is_empty() {
        return None;
    }
    Some((text, close))
}

fn is_expensive_fallback_expr(tokens: &[Tok]) -> bool {
    if tokens.is_empty() {
        return false;
    }
    // Single literal, single ident, or unary `-number` is cheap
    if tokens.len() == 1 {
        return false;
    }
    if tokens.len() == 2 && tokens[0].kind == TokKind::Symbol && tokens[0].text == "-" {
        return false;
    }
    for (i, t) in tokens.iter().enumerate() {
        // Collection literal or intrinsic call
        if t.kind == TokKind::Symbol
            && (t.text == "@"
                || matches!(t.text.as_str(), "#[" | "%[" | "~[")
                || (matches!(t.text.as_str(), "#" | "%" | "~")
                    && tokens.get(i + 1).is_some_and(|n| n.text == "[")))
        {
            return true;
        }
        // Known allocating / non-trivial methods or module functions
        if t.kind == TokKind::Ident
            && matches!(
                t.text.as_str(),
                "copy"
                    | "clone"
                    | "to_array"
                    | "to_packed"
                    | "to_seq"
                    | "with_capacity"
                    | "create"
                    | "concat"
                    | "slice"
                    | "collect"
                    | "from_text"
                    | "compile"
                    | "parse"
                    | "empty"
            )
        {
            return true;
        }
        // Any general function call `callee arg` (excluding `$Ctor` with a single literal/ident)
        if t.kind == TokKind::Ident
            && !matches!(
                t.text.as_str(),
                "if" | "then" | "else" | "and" | "or" | "not" | "true" | "false"
            )
            && !(i > 0 && tokens[i - 1].kind == TokKind::Symbol && tokens[i - 1].text == "$")
            && let Some(nx) = tokens.get(i + 1)
            && (matches!(
                nx.kind,
                TokKind::Ident | TokKind::Number | TokKind::StringLit | TokKind::CharLit
            ) || (nx.kind == TokKind::Symbol && matches!(nx.text.as_str(), "(" | "[" | "{")))
            && !matches!(nx.text.as_str(), "and" | "or" | "then" | "else")
        {
            return true;
        }
    }
    false
}

/// High-impact Squid performance & algebraic optimization lints with quick-fixes.
fn lint_optimizations(
    source: &str,
    tokens: &[Tok],
    imports: &[ParsedImport],
    decls: &[ParsedDecl],
    out: &mut Vec<LintDiagnostic>,
) {
    let lines = split_token_lines(tokens);

    let mut imported_namespaces: BTreeSet<&str> = BTreeSet::new();
    let mut std_map_namespaces: BTreeSet<&str> = BTreeSet::new();
    let mut std_map_bare_names: BTreeSet<&str> = BTreeSet::new();
    for imp in imports {
        let is_std_map = imp.path == "std/map" || imp.path == "./map";
        match &imp.kind {
            ImportKind::Namespace { alias } => {
                imported_namespaces.insert(alias.as_str());
                if is_std_map {
                    std_map_namespaces.insert(alias.as_str());
                }
            }
            ImportKind::Named { bindings, .. } if is_std_map => {
                for b in bindings {
                    if b.original_name == "Map" {
                        std_map_bare_names.insert(b.local_name.as_str());
                    }
                }
            }
            ImportKind::Named { .. } => {}
        }
    }

    // File-wide checks: `SUBOPTIMAL_BOXED_INT_MAP` (`std/map` `Map [U32, U32]` / `Map [U64, U64]`)
    for line in &lines {
        for i in 0..line.len() {
            if line[i].kind == TokKind::Ident
                && i + 5 < line.len()
                && line[i + 1].kind == TokKind::Symbol
                && line[i + 1].text == "["
                && line[i + 2].kind == TokKind::Ident
                && line[i + 3].kind == TokKind::Symbol
                && line[i + 3].text == ","
                && line[i + 4].kind == TokKind::Ident
                && line[i + 5].kind == TokKind::Symbol
                && line[i + 5].text == "]"
                && line[i + 2].text == line[i + 4].text
                && matches!(line[i + 2].text.as_str(), "U32" | "U64")
            {
                let is_qualified = i >= 2
                    && line[i - 1].kind == TokKind::Symbol
                    && line[i - 1].text == "."
                    && line[i - 2].kind == TokKind::Ident;
                let is_std_map_ref = if is_qualified {
                    line[i].text == "Map"
                        && std_map_namespaces.contains(line[i - 2].text.as_str())
                } else {
                    std_map_bare_names.contains(line[i].text.as_str())
                };
                if !is_std_map_ref {
                    continue;
                }
                let ty = line[i + 2].text.as_str();
                let unboxed = if ty == "U32" { "U32Map" } else { "U64Map" };
                let prefix = if ty == "U32" { "u32" } else { "u64" };
                out.push(LintDiagnostic {
                    code: "SUBOPTIMAL_BOXED_INT_MAP",
                    severity: LintSeverity::Hint,
                    tag: None,
                    start: line[i].start,
                    end: line[i + 5].end,
                    message: format!(
                        "`Map [{ty}, {ty}]` boxes buckets and dispatches `Hash`/`Eq`; for hot numeric maps consider zero-boxing `{unboxed}` (`{prefix}_with_capacity` / `{prefix}_get` / `{prefix}_insert`) from `std/map`"
                    ),
                    fix: None,
                });
            }
        }
    }

    for decl in decls {
        if !matches!(decl.kind.as_str(), "func" | "io" | "test") {
            continue;
        }
        let is_test = decl.kind == "test";
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .filter(|l| {
                l.first()
                    .is_some_and(|t| t.start >= decl.decl_start && t.end <= decl.decl_end)
            })
            .copied()
            .collect();
        if decl_lines.is_empty() {
            continue;
        }

        // Collect explicit scalar types for parameters and local `let` bindings
        let mut scalar_types: BTreeMap<String, String> = BTreeMap::new();
        // Scan declaration header line for `(name: U32)` etc.
        if let Some(hdr) = decl_lines.first() {
            for i in 0..hdr.len() {
                if hdr[i].kind == TokKind::Symbol
                    && hdr[i].text == "("
                    && i + 4 < hdr.len()
                    && hdr[i + 1].kind == TokKind::Ident
                    && hdr[i + 2].kind == TokKind::Symbol
                    && hdr[i + 2].text == ":"
                    && hdr[i + 3].kind == TokKind::Ident
                    && hdr[i + 4].kind == TokKind::Symbol
                    && hdr[i + 4].text == ")"
                    && matches!(
                        hdr[i + 3].text.as_str(),
                        "U8" | "U32" | "I32" | "U64" | "I64" | "F32" | "F64"
                    )
                {
                    scalar_types.insert(hdr[i + 1].text.clone(), hdr[i + 3].text.clone());
                }
            }
        }

        // First scan per-line non-loop optimizations and track explicit local scalar types
        for (li, line) in decl_lines.iter().enumerate() {
            if line.is_empty() {
                continue;
            }
            let indent = line[0].indent;

            if let Some(hint) = copy_for_view(source, line, &decl_lines[li + 1..]) {
                out.push(hint);
            }

            // Track `let name: Scalar = ...`
            if line.len() >= 5
                && line[0].kind == TokKind::Ident
                && line[0].text == "let"
                && line[1].kind == TokKind::Ident
                && line[2].kind == TokKind::Symbol
                && line[2].text == ":"
                && line[3].kind == TokKind::Ident
                && line[4].kind == TokKind::Symbol
                && line[4].text == "="
                && matches!(
                    line[3].text.as_str(),
                    "U8" | "U32" | "I32" | "U64" | "I64" | "F32" | "F64"
                )
            {
                scalar_types.insert(line[1].text.clone(), line[3].text.clone());
            }

            // 1. `LOOP_EXTEND_SINGLE_LITERAL`: `self.extend #[x]` / `@storage.extend xs #[x]` / `Array.extend xs #[x]`
            for i in 0..line.len() {
                // `self.extend #[x]` or `xs.extend #[x]`
                if i + 4 < line.len()
                    && line[i].kind == TokKind::Ident
                    && line[i + 1].kind == TokKind::Symbol
                    && line[i + 1].text == "."
                    && line[i + 2].kind == TokKind::Ident
                    && line[i + 2].text == "extend"
                    && let Some((elem, close)) = single_array_lit_inner(source, line, i + 3)
                {
                    let recv = &line[i].text;
                    out.push(LintDiagnostic {
                        code: "LOOP_EXTEND_SINGLE_LITERAL",
                        severity: LintSeverity::Warning,
                        tag: None,
                        start: line[i].start,
                        end: line[close].end,
                        message: format!(
                            "`{recv}.extend #[{elem}]` allocates a temporary 1-element array; use `{recv}.push {elem}` instead"
                        ),
                        fix: Some(LintFix {
                            title: format!("Replace with `{recv}.push {elem}`"),
                            edits: vec![LintEdit {
                                start: line[i].start,
                                end: line[close].end,
                                new_text: format!("{recv}.push {elem}"),
                            }],
                        }),
                    });
                }

                // `@storage.extend target #[x]`
                if i + 6 < line.len()
                    && line[i].kind == TokKind::Symbol
                    && line[i].text == "@"
                    && line[i + 1].kind == TokKind::Ident
                    && line[i + 1].text == "storage"
                    && line[i + 2].kind == TokKind::Symbol
                    && line[i + 2].text == "."
                    && line[i + 3].kind == TokKind::Ident
                    && line[i + 3].text == "extend"
                    && line[i + 4].kind == TokKind::Ident
                    && let Some((elem, close)) = single_array_lit_inner(source, line, i + 5)
                {
                    let target = &line[i + 4].text;
                    out.push(LintDiagnostic {
                        code: "LOOP_EXTEND_SINGLE_LITERAL",
                        severity: LintSeverity::Warning,
                        tag: None,
                        start: line[i].start,
                        end: line[close].end,
                        message: format!(
                            "`@storage.extend {target} #[{elem}]` allocates a temporary 1-element array; use `@storage.push {target} {elem}` instead"
                        ),
                        fix: Some(LintFix {
                            title: format!("Replace with `@storage.push {target} {elem}`"),
                            edits: vec![LintEdit {
                                start: line[i].start,
                                end: line[close].end,
                                new_text: format!("@storage.push {target} {elem}"),
                            }],
                        }),
                    });
                }

                // `Array.extend target #[x]` / `Packed.extend target #[x]` / `Seq.extend target #[x]`
                if i + 5 < line.len()
                    && line[i].kind == TokKind::Ident
                    && matches!(line[i].text.as_str(), "Array" | "Packed" | "Seq")
                    && line[i + 1].kind == TokKind::Symbol
                    && line[i + 1].text == "."
                    && line[i + 2].kind == TokKind::Ident
                    && line[i + 2].text == "extend"
                    && line[i + 3].kind == TokKind::Ident
                    && let Some((elem, close)) = single_array_lit_inner(source, line, i + 4)
                {
                    let ns = &line[i].text;
                    let target = &line[i + 3].text;
                    out.push(LintDiagnostic {
                        code: "LOOP_EXTEND_SINGLE_LITERAL",
                        severity: LintSeverity::Warning,
                        tag: None,
                        start: line[i].start,
                        end: line[close].end,
                        message: format!(
                            "`{ns}.extend {target} #[{elem}]` allocates a temporary 1-element array; use `{ns}.push {target} {elem}` instead"
                        ),
                        fix: Some(LintFix {
                            title: format!("Replace with `{ns}.push {target} {elem}`"),
                            edits: vec![LintEdit {
                                start: line[i].start,
                                end: line[close].end,
                                new_text: format!("{ns}.push {target} {elem}"),
                            }],
                        }),
                    });
                }
            }

            // 2. `EAGER_UNWRAP_OR_FALLBACK`: `unwrap_or (expensive_expr)` -> `unwrap_or_else (func () => expensive_expr)`
            for i in 0..line.len() {
                if line[i].kind == TokKind::Ident
                    && line[i].text == "unwrap_or"
                    && i + 2 < line.len()
                    && line[i + 1].kind == TokKind::Symbol
                    && line[i + 1].text == "("
                    && let Some(close) = find_matching_close(line, i + 1)
                {
                    let inner = &line[i + 2..close];
                    if is_expensive_fallback_expr(inner) {
                        let fallback_src = source[inner[0].start..inner.last().unwrap().end].trim();
                        out.push(LintDiagnostic {
                            code: "EAGER_UNWRAP_OR_FALLBACK",
                            severity: LintSeverity::Warning,
                            tag: None,
                            start: line[i].start,
                            end: line[close].end,
                            message: "`unwrap_or` evaluates its fallback eagerly on every call; use `unwrap_or_else (func () => ...)` to defer work when present".to_string(),
                            fix: Some(LintFix {
                                title: "Switch to lazy `unwrap_or_else (func () => ...)`".to_string(),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[close].end,
                                    new_text: format!("unwrap_or_else (func () => {fallback_src})"),
                                }],
                            }),
                        });
                    }
                }
            }

            // 3. `NEEDLESS_COLLECT_OR_COPY_IN_LOOP`: `for x in xs.copy:` / `for x in (collect src):` / `for x in (xs.slice s n):`
            if line[0].kind == TokKind::Ident
                && line[0].text == "for"
                && line.last().is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
                && let Some(in_idx) = line
                    .iter()
                    .position(|t| t.kind == TokKind::Ident && t.text == "in")
            {
                let src_toks = &line[in_idx + 1..line.len() - 1];
                // `for x in xs.copy:` or `for x in xs.clone:`
                if src_toks.len() == 3
                    && src_toks[0].kind == TokKind::Ident
                    && src_toks[1].kind == TokKind::Symbol
                    && src_toks[1].text == "."
                    && src_toks[2].kind == TokKind::Ident
                    && matches!(src_toks[2].text.as_str(), "copy" | "clone")
                {
                    let xs = &src_toks[0].text;
                    out.push(LintDiagnostic {
                        code: "NEEDLESS_COLLECT_OR_COPY_IN_LOOP",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: src_toks[0].start,
                        end: src_toks[2].end,
                        message: format!(
                            "Copying `{xs}` just to iterate wastes an O(n) allocation; iterate over `{xs}` directly"
                        ),
                        fix: Some(LintFix {
                            title: format!("Iterate over `{xs}` without copying"),
                            edits: vec![LintEdit {
                                start: src_toks[0].start,
                                end: src_toks[2].end,
                                new_text: xs.clone(),
                            }],
                        }),
                    });
                }
                // `for x in (collect iter):` or `for x in collect iter:`
                let (unwrapped, full_start, full_end) = if src_toks.len() >= 3
                    && src_toks[0].kind == TokKind::Symbol
                    && src_toks[0].text == "("
                    && find_matching_close(src_toks, 0) == Some(src_toks.len() - 1)
                {
                    (
                        &src_toks[1..src_toks.len() - 1],
                        src_toks[0].start,
                        src_toks.last().unwrap().end,
                    )
                } else if !src_toks.is_empty() {
                    (src_toks, src_toks[0].start, src_toks.last().unwrap().end)
                } else {
                    (&[][..], 0, 0)
                };
                if unwrapped.len() >= 2
                    && unwrapped[0].kind == TokKind::Ident
                    && unwrapped[0].text == "collect"
                {
                    let inner_iter = source[unwrapped[1].start..unwrapped.last().unwrap().end].trim();
                    out.push(LintDiagnostic {
                        code: "NEEDLESS_COLLECT_OR_COPY_IN_LOOP",
                        severity: LintSeverity::Warning,
                        tag: Some(LintTag::Unnecessary),
                        start: full_start,
                        end: full_end,
                        message: "Collecting an iterator only to immediately loop over it allocates unnecessarily; iterate directly".to_string(),
                        fix: Some(LintFix {
                            title: format!("Iterate over `{inner_iter}` directly"),
                            edits: vec![LintEdit {
                                start: full_start,
                                end: full_end,
                                new_text: inner_iter.to_string(),
                            }],
                        }),
                    });
                } else if unwrapped.len() >= 4
                    && unwrapped[0].kind == TokKind::Ident
                    && unwrapped[1].text == "."
                    && unwrapped[2].text == "slice"
                {
                    // A whole-array slice has no bounds calculation to preserve. Keep
                    // the copy if the loop could use or modify the original array.
                    let fix = match unwrapped {
                        [namespace, _, _, array, zero, receiver, dot, member]
                            if namespace.text == "Array"
                                && array.kind == TokKind::Ident
                                && matches!(zero.text.as_str(), "0" | "0u32")
                                && receiver.text == array.text
                                && dot.text == "."
                                && member.text == "length"
                                && decl_lines[li + 1..]
                                    .iter()
                                    .take_while(|line| line[0].indent > indent)
                                    .all(|line| !line.iter().any(|t| t.text == array.text)) =>
                        {
                            Some(LintFix {
                                title: format!("Iterate over `{}` without slicing", array.text),
                                edits: vec![LintEdit {
                                    start: full_start,
                                    end: full_end,
                                    new_text: array.text.clone(),
                                }],
                            })
                        }
                        _ => None,
                    };
                    out.push(LintDiagnostic {
                        code: "NEEDLESS_COLLECT_OR_COPY_IN_LOOP",
                        severity: LintSeverity::Hint,
                        tag: None,
                        start: full_start,
                        end: full_end,
                        message: "Iterating over a copied slice allocates; consider a zero-copy view or an index loop".to_string(),
                        fix,
                    });
                }
            }

            // 4. `DOUBLE_MAP_LOOKUP`: `if map.contains k m:` followed by `map.get k m` in its body
            if line[0].kind == TokKind::Ident
                && line[0].text == "if"
                && line.last().is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
            {
                let cond = &line[1..line.len() - 1];
                let lookup_info = if cond.len() == 5
                    && cond[0].kind == TokKind::Ident
                    && cond[1].kind == TokKind::Symbol
                    && cond[1].text == "."
                    && cond[2].kind == TokKind::Ident
                    && cond[2].text == "contains"
                    && cond[3].kind == TokKind::Ident
                    && cond[4].kind == TokKind::Ident
                {
                    Some((Some(cond[0].text.as_str()), cond[3].text.as_str(), cond[4].text.as_str()))
                } else if cond.len() == 3
                    && cond[0].kind == TokKind::Ident
                    && cond[0].text == "contains"
                    && cond[1].kind == TokKind::Ident
                    && cond[2].kind == TokKind::Ident
                {
                    Some((None, cond[1].text.as_str(), cond[2].text.as_str()))
                } else {
                    None
                };
                if let Some((ns, key_name, map_name)) = lookup_info {
                    let mut scan = li + 1;
                    let mut found_get = false;
                    while scan < decl_lines.len() && decl_lines[scan][0].indent > indent {
                        let bl = decl_lines[scan];
                        for k in 0..bl.len() {
                            let matched = match ns {
                                Some(m) => {
                                    k + 4 < bl.len()
                                        && bl[k].text == m
                                        && bl[k + 1].text == "."
                                        && bl[k + 2].text == "get"
                                        && bl[k + 3].text == key_name
                                        && bl[k + 4].text == map_name
                                }
                                None => {
                                    k + 2 < bl.len()
                                        && bl[k].text == "get"
                                        && bl[k + 1].text == key_name
                                        && bl[k + 2].text == map_name
                                }
                            };
                            if matched {
                                found_get = true;
                                break;
                            }
                        }
                        if found_get {
                            break;
                        }
                        scan += 1;
                    }
                    if found_get {
                        let get_call = match ns {
                            Some(m) => format!("{m}.get {key_name} {map_name}"),
                            None => format!("get {key_name} {map_name}"),
                        };
                        out.push(LintDiagnostic {
                            code: "DOUBLE_MAP_LOOKUP",
                            severity: LintSeverity::Warning,
                            tag: None,
                            start: cond[0].start,
                            end: cond.last().unwrap().end,
                            message: format!(
                                "Double hash lookup on `{map_name}` (`contains` then `get`); combine into `if let $Just value = {get_call}:` for a single probe"
                            ),
                            fix: None,
                        });
                    }
                }
            }

            // 5. `ALGEBRAIC_SIMPLIFICATION` (skip inside `test` blocks so identity tests aren't flagged)
            if !is_test {
                // `not (not <expr>)` -> `<expr>`
                for i in 0..line.len() {
                    if line[i].kind == TokKind::Ident
                        && line[i].text == "not"
                        && i + 4 < line.len()
                        && line[i + 1].kind == TokKind::Symbol
                        && line[i + 1].text == "("
                        && line[i + 2].kind == TokKind::Ident
                        && line[i + 2].text == "not"
                        && let Some(close) = find_matching_close(line, i + 1)
                        && close > i + 3
                    {
                        let inner = source[line[i + 3].start..line[close - 1].end].trim();
                        out.push(LintDiagnostic {
                            code: "ALGEBRAIC_SIMPLIFICATION",
                            severity: LintSeverity::Hint,
                            tag: Some(LintTag::Unnecessary),
                            start: line[i].start,
                            end: line[close].end,
                            message: format!("Double negation `not (not {inner})` simplifies to `{inner}`"),
                            fix: Some(LintFix {
                                title: format!("Simplify to `{inner}`"),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[close].end,
                                    new_text: inner.to_string(),
                                }],
                            }),
                        });
                    }
                }

                // Identity arithmetic/bitwise ops: `x + 0`, `0 + x`, `x - 0`, `x * 1`, `1 * x`,
                // `x / 1`, `x << 0`, `x >> 0`, `x | 0`, `0 | x`, `x ^ 0`, `0 ^ x`, and zeroing `x * 0` / `x & 0`
                for i in 1..line.len().saturating_sub(1) {
                    if line[i].kind != TokKind::Symbol {
                        continue;
                    }
                    let op = line[i].text.as_str();
                    if !matches!(op, "+" | "-" | "*" | "/" | "<<" | ">>" | "|" | "^" | "&") {
                        continue;
                    }
                    let lhs = &line[i - 1];
                    let rhs = &line[i + 1];
                    // Ensure neither side is bound tighter to an adjacent operator/member/index
                    let prev_ok = i < 2
                        || matches!(
                            line[i - 2].text.as_str(),
                            "=" | ":=" | "return" | "(" | "[" | "," | "if" | "then" | "else" | "and" | "or" | "=>" | ":"
                        );
                    let next_ok = i + 2 >= line.len()
                        || matches!(
                            line[i + 2].text.as_str(),
                            ")" | "]" | "," | ":" | "then" | "else" | "and" | "or"
                        );
                    if !prev_ok || !next_ok {
                        continue;
                    }

                    let rhs_ident_ok = rhs.kind == TokKind::Ident
                        && !matches!(rhs.text.as_str(), "true" | "false" | "not" | "and" | "or");
                    let lhs_ident_ok = lhs.kind == TokKind::Ident
                        && !matches!(lhs.text.as_str(), "true" | "false" | "not" | "and" | "or");

                    let simplified_to: Option<(&str, &str)> = if lhs_ident_ok && is_int_zero_lit(rhs) {
                        match op {
                            "+" | "-" | "<<" | ">>" | "|" | "^" => {
                                Some((lhs.text.as_str(), "identity operation"))
                            }
                            "*" | "&" => Some(("0", "always evaluates to 0")),
                            _ => None,
                        }
                    } else if rhs_ident_ok && is_int_zero_lit(lhs) {
                        match op {
                            "+" | "|" | "^" => Some((rhs.text.as_str(), "identity operation")),
                            "*" | "&" => Some(("0", "always evaluates to 0")),
                            _ => None,
                        }
                    } else if lhs_ident_ok && is_int_one_lit(rhs) && matches!(op, "*" | "/") {
                        Some((lhs.text.as_str(), "identity operation"))
                    } else if rhs_ident_ok && is_int_one_lit(lhs) && op == "*" {
                        Some((rhs.text.as_str(), "identity operation"))
                    } else {
                        None
                    };

                    if let Some((replacement, reason)) = simplified_to {
                        let expr_txt = source[lhs.start..rhs.end].trim();
                        let fix = if reason == "identity operation" {
                            Some(LintFix {
                                title: format!("Simplify `{expr_txt}` to `{replacement}`"),
                                edits: vec![LintEdit {
                                    start: lhs.start,
                                    end: rhs.end,
                                    new_text: replacement.to_string(),
                                }],
                            })
                        } else {
                            None
                        };
                        out.push(LintDiagnostic {
                            code: "ALGEBRAIC_SIMPLIFICATION",
                            severity: LintSeverity::Hint,
                            tag: Some(LintTag::Unnecessary),
                            start: lhs.start,
                            end: rhs.end,
                            message: format!("`{expr_txt}` is a redundant {reason} (`{replacement}`)"),
                            fix,
                        });
                    }
                }
            }

            // 6. `REDUNDANT_IDENTITY_CAST`: `x.to_u32` when `x` is explicitly `: U32` (skip tests)
            if !is_test && !scalar_types.is_empty() {
                for i in 0..line.len().saturating_sub(2) {
                    if line[i].kind == TokKind::Ident
                        && line[i + 1].kind == TokKind::Symbol
                        && line[i + 1].text == "."
                        && line[i + 2].kind == TokKind::Ident
                        && !(i > 0 && line[i - 1].kind == TokKind::Symbol && line[i - 1].text == ".")
                        && let Some(ty) = scalar_types.get(&line[i].text)
                    {
                        let expected_method = match ty.as_str() {
                            "U8" => "to_u8",
                            "U32" => "to_u32",
                            "I32" => "to_i32",
                            "U64" => "to_u64",
                            "I64" => "to_i64",
                            "F32" => "to_f32",
                            "F64" => "to_f64",
                            _ => "",
                        };
                        if line[i + 2].text == expected_method {
                            let var = &line[i].text;
                            out.push(LintDiagnostic {
                                code: "REDUNDANT_IDENTITY_CAST",
                                severity: LintSeverity::Hint,
                                tag: Some(LintTag::Unnecessary),
                                start: line[i + 1].start,
                                end: line[i + 2].end,
                                message: format!(
                                    "`{var}` is already `{ty}`; `.{expected_method}` is a redundant identity cast"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Remove redundant `.{expected_method}`"),
                                    edits: vec![LintEdit {
                                        start: line[i + 1].start,
                                        end: line[i + 2].end,
                                        new_text: String::new(),
                                    }],
                                }),
                            });
                        }
                    }
                }
            }

            // 7. Loop-body optimization passes (`for ...:` / `while ...:`)
            if line[0].kind == TokKind::Ident
                && matches!(line[0].text.as_str(), "for" | "while")
                && line.last().is_some_and(|t| t.kind == TokKind::Symbol && t.text == ":")
            {
                let for_line_start = source[..line[0].start]
                    .rfind('\n')
                    .map(|p| p + 1)
                    .unwrap_or(0);
                let for_indent_str = " ".repeat(indent);

                // Collect loop-local variables (loop header binders, inner `let`/`use` binders, and rebound targets)
                let mut loop_vars: BTreeSet<String> = BTreeSet::new();
                loop_vars.insert("self".to_string());
                let pat_start = attached_loop_label_at(line, 0).map_or(1, |(_, after)| after);
                if line[0].text == "while"
                    && line
                        .get(pat_start)
                        .is_some_and(|t| t.kind == TokKind::Ident && t.text == "let")
                    && let Some(eq_idx) =
                        find_top_level_token(line, pat_start + 1, TokKind::Symbol, "=")
                {
                    for (name, _, _) in extract_pattern_bindings(&line[pat_start + 1..eq_idx]) {
                        loop_vars.insert(name);
                    }
                } else if let Some(in_idx) = line
                    .iter()
                    .enumerate()
                    .skip(pat_start)
                    .find(|(_, t)| t.kind == TokKind::Ident && t.text == "in")
                    .map(|(idx, _)| idx)
                {
                    for t in &line[pat_start..in_idx] {
                        if t.kind == TokKind::Ident && t.text != "_" {
                            loop_vars.insert(t.text.clone());
                        }
                    }
                }

                // Collect end of loop body & all variables mutated/bound inside the loop
                let mut loop_end = li + 1;
                while loop_end < decl_lines.len() && decl_lines[loop_end][0].indent > indent {
                    let bl = decl_lines[loop_end];
                    if matches!(bl[0].text.as_str(), "let" | "use") && bl.len() >= 2 {
                        let sep = if bl[0].text == "let" {
                            find_top_level_token(bl, 1, TokKind::Symbol, "=")
                        } else {
                            find_top_level_token(bl, 1, TokKind::Symbol, "<-")
                                .or_else(|| find_top_level_token(bl, 1, TokKind::Symbol, "<~"))
                        };
                        if let Some(sep_idx) = sep {
                            for (name, _, _) in extract_pattern_bindings(&bl[1..sep_idx]) {
                                loop_vars.insert(name);
                            }
                        }
                    }
                    if bl.len() >= 2 && bl[0].kind == TokKind::Ident && bl[1].text == ":=" {
                        loop_vars.insert(bl[0].text.clone());
                    }
                    // Also track `xs[i] := ...` mutations and `(a, b) := ...` tuple rebindings
                    if bl[0].kind == TokKind::Ident
                        && bl.iter().any(|t| t.kind == TokKind::Symbol && t.text == ":=")
                    {
                        loop_vars.insert(bl[0].text.clone());
                    } else if bl[0].kind == TokKind::Symbol
                        && bl[0].text == "("
                        && let Some(assign_idx) =
                            find_top_level_token(bl, 0, TokKind::Symbol, ":=")
                    {
                        for (name, _, _) in extract_pattern_bindings(&bl[..assign_idx]) {
                            loop_vars.insert(name);
                        }
                    }
                    // `if let <pat> = ...` / `else if let <pat> = ...` / `while[lbl]? let <pat> = ...` binders
                    if bl[0].kind == TokKind::Ident
                        && matches!(bl[0].text.as_str(), "if" | "else" | "while")
                        && let Some(let_idx) = if bl[0].text == "while" {
                            let after_lbl =
                                attached_loop_label_at(bl, 0).map_or(1, |(_, after)| after);
                            if bl
                                .get(after_lbl)
                                .is_some_and(|t| t.kind == TokKind::Ident && t.text == "let")
                            {
                                Some(after_lbl)
                            } else {
                                None
                            }
                        } else if bl.len() > 2
                            && bl[1].kind == TokKind::Ident
                            && bl[1].text == "let"
                        {
                            Some(1usize)
                        } else if bl[0].text == "else"
                            && bl.len() > 3
                            && bl[1].kind == TokKind::Ident
                            && bl[1].text == "if"
                            && bl[2].kind == TokKind::Ident
                            && bl[2].text == "let"
                        {
                            Some(2usize)
                        } else {
                            None
                        }
                        && let Some(eq_idx) =
                            find_top_level_token(bl, let_idx + 1, TokKind::Symbol, "=")
                    {
                        for (name, _, _) in extract_pattern_bindings(&bl[let_idx + 1..eq_idx]) {
                            loop_vars.insert(name);
                        }
                    }
                    // Lambda parameters anywhere on the line (`func xs => ...`, `func (a: T) -> b => ...`)
                    for name in extract_lambda_param_bindings(bl) {
                        loop_vars.insert(name);
                    }
                    // `case` arm pattern binders (`$Just xs => ...`, `$"{a},{b}" => ...`)
                    if let Some(arrow_idx) = find_top_level_token(bl, 0, TokKind::Symbol, "=>") {
                        let starts_stmt = bl[0].kind == TokKind::Ident
                            && matches!(
                                bl[0].text.as_str(),
                                "func"
                                    | "let"
                                    | "use"
                                    | "if"
                                    | "else"
                                    | "for"
                                    | "while"
                                    | "return"
                            );
                        let has_func_or_assign = bl[..arrow_idx].iter().any(|t| {
                            (t.kind == TokKind::Ident && t.text == "func")
                                || (t.kind == TokKind::Symbol && t.text == ":=")
                        });
                        if !starts_stmt && !has_func_or_assign {
                            let pat_toks = &bl[..arrow_idx];
                            for (name, _, _) in extract_pattern_bindings(pat_toks) {
                                loop_vars.insert(name);
                            }
                            for t in pat_toks {
                                if t.kind == TokKind::StringLit && t.text.starts_with("$\"") {
                                    for (rs, re) in template_interp_ranges(&t.text) {
                                        let sub = lex_source(&t.text[rs..re]);
                                        for (name, _, _) in extract_pattern_bindings(&sub) {
                                            loop_vars.insert(name);
                                        }
                                    }
                                }
                            }
                        }
                    }
                    // Inner `for` binders
                    if bl[0].kind == TokKind::Ident
                        && bl[0].text == "for"
                        && let Some(inner_in) = bl
                            .iter()
                            .enumerate()
                            .skip(attached_loop_label_at(bl, 0).map_or(1, |(_, after)| after))
                            .find(|(_, t)| t.kind == TokKind::Ident && t.text == "in")
                            .map(|(idx, _)| idx)
                    {
                        let inner_pat_start =
                            attached_loop_label_at(bl, 0).map_or(1, |(_, after)| after);
                        for t in &bl[inner_pat_start..inner_in] {
                            if t.kind == TokKind::Ident && t.text != "_" {
                                loop_vars.insert(t.text.clone());
                            }
                        }
                    }
                    loop_end += 1;
                }

                let direct_body_indent = if li + 1 < loop_end {
                    decl_lines[li + 1][0].indent
                } else {
                    indent + 2
                };

                for bl in &decl_lines[li + 1..loop_end] {
                    // 7a. `QUADRATIC_CONCAT_IN_LOOP`: `xs := Array.concat self ...` / `xs := self.concat ...` / `@array.concat self ...`
                    if bl.len() >= 5
                        && bl[0].kind == TokKind::Ident
                        && bl[1].kind == TokKind::Symbol
                        && bl[1].text == ":="
                    {
                        let target = &bl[0].text;
                        let rhs = &bl[2..];

                        // `xs := self.concat <other>`
                        if rhs.len() >= 4
                            && rhs[0].kind == TokKind::Ident
                            && rhs[0].text == "self"
                            && rhs[1].kind == TokKind::Symbol
                            && rhs[1].text == "."
                            && rhs[2].kind == TokKind::Ident
                            && rhs[2].text == "concat"
                        {
                            let fix = if let Some((elem, close)) =
                                single_array_lit_inner(source, rhs, 3)
                                && close == rhs.len() - 1
                            {
                                Some(LintFix {
                                    title: format!("Replace O(n²) concat with `{target} := self.push {elem}`"),
                                    edits: vec![LintEdit {
                                        start: rhs[0].start,
                                        end: rhs.last().unwrap().end,
                                        new_text: format!("self.push {elem}"),
                                    }],
                                })
                            } else {
                                let other = source[rhs[3].start..rhs.last().unwrap().end].trim();
                                Some(LintFix {
                                    title: format!("Replace O(n²) concat with `{target} := self.extend {other}`"),
                                    edits: vec![LintEdit {
                                        start: rhs[0].start,
                                        end: rhs.last().unwrap().end,
                                        new_text: format!("self.extend {other}"),
                                    }],
                                })
                            };
                            out.push(LintDiagnostic {
                                code: "QUADRATIC_CONCAT_IN_LOOP",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: rhs[0].start,
                                end: rhs.last().unwrap().end,
                                message: "Calling `.concat` inside a loop reallocates and copies all elements every iteration (O(n²)); use `.push` or `.extend` in place".to_string(),
                                fix,
                            });
                        }

                        // `xs := Array.concat self <other>` / `Packed.concat self <other>` / `@array.concat self <other>`
                        let concat_after_self = if rhs.len() >= 5
                            && rhs[0].kind == TokKind::Ident
                            && matches!(rhs[0].text.as_str(), "Array" | "Packed")
                            && rhs[1].text == "."
                            && rhs[2].text == "concat"
                            && rhs[3].text == "self"
                        {
                            Some(4usize)
                        } else if rhs.len() >= 6
                            && rhs[0].text == "@"
                            && rhs[1].text == "array"
                            && rhs[2].text == "."
                            && rhs[3].text == "concat"
                            && rhs[4].text == "self"
                        {
                            Some(5usize)
                        } else {
                            None
                        };
                        if let Some(arg_idx) = concat_after_self {
                            let fix = if let Some((elem, close)) =
                                single_array_lit_inner(source, rhs, arg_idx)
                                && close == rhs.len() - 1
                            {
                                Some(LintFix {
                                    title: format!("Replace O(n²) concat with `{target} := self.push {elem}`"),
                                    edits: vec![LintEdit {
                                        start: rhs[0].start,
                                        end: rhs.last().unwrap().end,
                                        new_text: format!("self.push {elem}"),
                                    }],
                                })
                            } else {
                                let other =
                                    source[rhs[arg_idx].start..rhs.last().unwrap().end].trim();
                                Some(LintFix {
                                    title: format!("Replace O(n²) concat with `{target} := self.extend {other}`"),
                                    edits: vec![LintEdit {
                                        start: rhs[0].start,
                                        end: rhs.last().unwrap().end,
                                        new_text: format!("self.extend {other}"),
                                    }],
                                })
                            };
                            out.push(LintDiagnostic {
                                code: "QUADRATIC_CONCAT_IN_LOOP",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: rhs[0].start,
                                end: rhs.last().unwrap().end,
                                message: "Calling `concat` inside a loop reallocates and copies all elements every iteration (O(n²)); use `self.push` or `self.extend` in place".to_string(),
                                fix,
                            });
                        }

                        // 7b. `ARRAY_SET_IN_LOOP`: `xs := @array.set self i v` -> `xs[i] := v`
                        if rhs.len() >= 7
                            && rhs[0].text == "@"
                            && rhs[1].text == "array"
                            && rhs[2].text == "."
                            && rhs[3].text == "set"
                            && rhs[4].text == "self"
                        {
                            let idx_tok = &rhs[5];
                            let val_src = source[rhs[6].start..rhs.last().unwrap().end].trim();
                            if matches!(idx_tok.kind, TokKind::Ident | TokKind::Number) {
                                out.push(LintDiagnostic {
                                    code: "ARRAY_SET_IN_LOOP",
                                    severity: LintSeverity::Hint,
                                    tag: None,
                                    start: bl[0].start,
                                    end: bl.last().unwrap().end,
                                    message: format!(
                                        "Prefer direct in-place indexed update `{target}[{}] := {val_src}` inside a loop",
                                        idx_tok.text
                                    ),
                                    fix: Some(LintFix {
                                        title: format!("Replace with `{target}[{}] := {val_src}`", idx_tok.text),
                                        edits: vec![LintEdit {
                                            start: bl[0].start,
                                            end: bl.last().unwrap().end,
                                            new_text: format!("{target}[{}] := {val_src}", idx_tok.text),
                                        }],
                                    }),
                                });
                            }
                        }
                    }

                    // `ARRAY_SET_IN_LOOP` for `Array.set xs i v` inside loop
                    for k in 0..bl.len().saturating_sub(2) {
                        if bl[k].kind == TokKind::Ident
                            && bl[k].text == "Array"
                            && bl[k + 1].text == "."
                            && bl[k + 2].text == "set"
                        {
                            out.push(LintDiagnostic {
                                code: "ARRAY_SET_IN_LOOP",
                                severity: LintSeverity::Hint,
                                tag: None,
                                start: bl[k].start,
                                end: bl[k + 2].end,
                                message: "`Array.set` wraps in `Maybe #[T]`; prefer direct in-place `xs[i] := value` on uniquely owned arrays inside loops".to_string(),
                                fix: None,
                            });
                        }
                    }

                    // 7c. `LOOP_COPY_OVERHEAD`: copying an outer loop-invariant variable inside a loop
                    // Skip `for x in outer.copy:` (already handled by NEEDLESS_COLLECT_OR_COPY_IN_LOOP)
                    if !(bl[0].kind == TokKind::Ident && bl[0].text == "for") {
                        for k in 0..bl.len().saturating_sub(2) {
                            let invariant_copy = if bl[k].kind == TokKind::Ident
                                && bl[k + 1].kind == TokKind::Symbol
                                && bl[k + 1].text == "."
                                && bl[k + 2].kind == TokKind::Ident
                                && matches!(bl[k + 2].text.as_str(), "copy" | "clone")
                                && !(k > 0
                                    && bl[k - 1].kind == TokKind::Symbol
                                    && bl[k - 1].text == ".")
                                && !matches!(
                                    bl[k].text.as_str(),
                                    "Array" | "Packed" | "Seq" | "self"
                                )
                                && !imported_namespaces.contains(bl[k].text.as_str())
                                && !loop_vars.contains(&bl[k].text)
                            {
                                Some((bl[k].text.as_str(), bl[k].start, bl[k + 2].end))
                            } else if k + 3 < bl.len()
                                && bl[k].kind == TokKind::Ident
                                && matches!(bl[k].text.as_str(), "Array" | "Packed")
                                && bl[k + 1].text == "."
                                && matches!(bl[k + 2].text.as_str(), "copy" | "clone")
                                && bl[k + 3].kind == TokKind::Ident
                                && !loop_vars.contains(&bl[k + 3].text)
                            {
                                Some((bl[k + 3].text.as_str(), bl[k].start, bl[k + 3].end))
                            } else if k + 4 < bl.len()
                                && bl[k].text == "@"
                                && bl[k + 1].text == "storage"
                                && bl[k + 2].text == "."
                                && bl[k + 3].text == "copy"
                                && bl[k + 4].kind == TokKind::Ident
                                && !loop_vars.contains(&bl[k + 4].text)
                            {
                                Some((bl[k + 4].text.as_str(), bl[k].start, bl[k + 4].end))
                            } else {
                                None
                            };

                            if let Some((var, s, e)) = invariant_copy {
                                out.push(LintDiagnostic {
                                    code: "LOOP_COPY_OVERHEAD",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: s,
                                    end: e,
                                    message: format!(
                                        "Copying loop-invariant `{var}` on every iteration causes repeated heap allocation; hoist before the loop, borrow `&{var}[..]`, or `@freeze {var}` once"
                                    ),
                                    fix: None,
                                });
                            }
                        }
                    }

                    // 7d. `LOOP_INVARIANT_WORK`: heavy compilation/conversion on literals or invariant outer vars inside a loop
                    // With one-click hoist fix when it's `let v = <expr>` at direct loop body indent!
                    if bl.len() >= 5
                        && bl[0].kind == TokKind::Ident
                        && bl[0].text == "let"
                        && bl[1].kind == TokKind::Ident
                        && bl[1].text != "_"
                    {
                        if let Some(eq_idx) = bl
                            .iter()
                            .position(|t| t.kind == TokKind::Symbol && t.text == "=")
                        {
                            let rhs = &bl[eq_idx + 1..];
                            let has_else = rhs.iter().any(|t| t.kind == TokKind::Ident && t.text == "else");
                            if !rhs.is_empty() && !has_else {
                                let is_heavy_call = (rhs.len() >= 4
                                    && rhs[0].kind == TokKind::Ident
                                    && rhs[1].text == "."
                                    && rhs[2].kind == TokKind::Ident
                                    && matches!(
                                        (rhs[0].text.as_str(), rhs[2].text.as_str()),
                                        ("regex", "compile" | "compile_bytes")
                                            | ("bytes", "from_text")
                                            | ("json", "parse" | "parse_text")
                                            | ("text", "lines" | "split_whitespace")
                                            | ("Packed", "to_array" | "to_seq")
                                            | ("Seq", "to_array" | "to_packed")
                                            | ("Array", "from_packed" | "from_seq" | "to_packed" | "to_seq")
                                    ))
                                    || (rhs.len() == 3
                                        && rhs[0].kind == TokKind::Ident
                                        && rhs[1].text == "."
                                        && matches!(
                                            rhs[2].text.as_str(),
                                            "to_array" | "to_packed" | "to_seq"
                                        ));

                                if is_heavy_call {
                                    // Verify no identifier in `rhs` (outside module/method name) references any loop_var
                                    let mut depends_on_loop = false;
                                    for (ri, rt) in rhs.iter().enumerate() {
                                        if ri > 0 && rhs[ri - 1].text == "." {
                                            continue;
                                        }
                                        if rt.kind == TokKind::Ident && loop_vars.contains(&rt.text) {
                                            depends_on_loop = true;
                                            break;
                                        }
                                    }
                                    if !depends_on_loop {
                                        let binding_name = &bl[1].text;
                                        let can_hoist = bl[0].indent == direct_body_indent;
                                        let fix = if can_hoist {
                                            let bl_line_start = source[..bl[0].start]
                                                .rfind('\n')
                                                .map(|p| p + 1)
                                                .unwrap_or(0);
                                            let bl_line_end = source[bl.last().unwrap().end..]
                                                .find('\n')
                                                .map(|p| bl.last().unwrap().end + p + 1)
                                                .unwrap_or(source.len());
                                            let stmt_trimmed =
                                                source[bl[0].start..bl.last().unwrap().end].trim();
                                            Some(LintFix {
                                                title: format!(
                                                    "Hoist invariant `let {binding_name} = ...` above `for` loop"
                                                ),
                                                edits: vec![
                                                    LintEdit {
                                                        start: for_line_start,
                                                        end: for_line_start,
                                                        new_text: format!(
                                                            "{for_indent_str}{stmt_trimmed}\n"
                                                        ),
                                                    },
                                                    LintEdit {
                                                        start: bl_line_start,
                                                        end: bl_line_end,
                                                        new_text: String::new(),
                                                    },
                                                ],
                                            })
                                        } else {
                                            None
                                        };
                                        out.push(LintDiagnostic {
                                            code: "LOOP_INVARIANT_WORK",
                                            severity: LintSeverity::Warning,
                                            tag: None,
                                            start: bl[0].start,
                                            end: bl.last().unwrap().end,
                                            message: format!(
                                                "Loop-invariant work in `let {binding_name} = ...` runs on every iteration; hoist it before the `for` loop"
                                            ),
                                            fix,
                                        });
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

fn is_simple_value_tok(tok: &Tok) -> bool {
    matches!(tok.kind, TokKind::Ident | TokKind::Number | TokKind::CharLit)
        && !matches!(
            tok.text.as_str(),
            "if" | "then" | "else" | "case" | "of" | "func" | "let" | "return" | "and" | "or" | "not"
        )
}

fn is_any_zero_lit(tok: &Tok) -> bool {
    tok.kind == TokKind::Number
        && matches!(
            tok.text.as_str(),
            "0" | "0u8" | "0u32" | "0u64" | "0i32" | "0i64" | "0.0" | "0.0f32" | "0.0f64"
        )
}

fn is_wrapped_in_single_parens(s: &str) -> bool {
    if !(s.starts_with('(') && s.ends_with(')')) {
        return false;
    }
    let mut depth = 0i32;
    for (idx, ch) in s.char_indices() {
        match ch {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth == 0 && idx + 1 < s.len() {
                    return false;
                }
            }
            _ => {}
        }
    }
    depth == 0
}

fn format_curried_arg(src: &str) -> String {
    let trimmed = src.trim();
    if (trimmed.contains(' ') || trimmed.starts_with('-'))
        && !is_wrapped_in_single_parens(trimmed)
        && !(trimmed.starts_with("#[") && trimmed.ends_with(']'))
        && !(trimmed.starts_with("%[") && trimmed.ends_with(']'))
        && !(trimmed.starts_with("~[") && trimmed.ends_with(']'))
        && !(trimmed.starts_with('"') && trimmed.ends_with('"'))
    {
        format!("({trimmed})")
    } else {
        trimmed.to_string()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum StorageExtendKind {
    Array,
    View,
    Packed,
    Seq,
    ArrayOfViews,
}

fn classify_storage_type(tokens: &[Tok], start: usize) -> Option<StorageExtendKind> {
    let mut i = start;
    if i < tokens.len() && tokens[i].kind == TokKind::Ident && tokens[i].text == "own" {
        i += 1;
    }
    if i >= tokens.len() {
        return None;
    }
    let tok = &tokens[i];
    if tok.kind == TokKind::Symbol {
        let (kind, next_idx) = match tok.text.as_str() {
            "&[" => (Some(StorageExtendKind::View), i + 1),
            "#[" => (Some(StorageExtendKind::Array), i + 1),
            "%[" => (Some(StorageExtendKind::Packed), i + 1),
            "~[" => (Some(StorageExtendKind::Seq), i + 1),
            "&" if i + 1 < tokens.len() && tokens[i + 1].text == "[" => {
                (Some(StorageExtendKind::View), i + 2)
            }
            "#" if i + 1 < tokens.len() && tokens[i + 1].text == "[" => {
                (Some(StorageExtendKind::Array), i + 2)
            }
            "%" if i + 1 < tokens.len() && tokens[i + 1].text == "[" => {
                (Some(StorageExtendKind::Packed), i + 2)
            }
            "~" if i + 1 < tokens.len() && tokens[i + 1].text == "[" => {
                (Some(StorageExtendKind::Seq), i + 2)
            }
            _ => (None, i),
        };
        if kind == Some(StorageExtendKind::Array)
            && next_idx < tokens.len()
            && (tokens[next_idx].text == "&["
                || (tokens[next_idx].text == "&"
                    && next_idx + 1 < tokens.len()
                    && tokens[next_idx + 1].text == "["))
        {
            return Some(StorageExtendKind::ArrayOfViews);
        }
        if kind.is_some() {
            return kind;
        }
    }
    if tok.kind == TokKind::Ident {
        match tok.text.as_str() {
            "Array" => return Some(StorageExtendKind::Array),
            "View" => return Some(StorageExtendKind::View),
            "Packed" => return Some(StorageExtendKind::Packed),
            "Seq" => return Some(StorageExtendKind::Seq),
            _ => {}
        }
    }
    None
}

fn collect_unannotated_params<'a>(decl_lines: &[&'a [Tok]]) -> BTreeSet<&'a str> {
    let mut out = BTreeSet::new();
    for (li, line) in decl_lines.iter().enumerate() {
        let mut idx = 0usize;
        if li == 0 {
            // Skip `pub`/`comptime`/`func`/`io` and decl name
            while idx < line.len()
                && matches!(line[idx].text.as_str(), "pub" | "comptime" | "func" | "io")
            {
                idx += 1;
            }
            // Skip function name (possibly `Type.method`)
            if idx < line.len() && line[idx].kind == TokKind::Ident {
                idx += 1;
                while idx + 1 < line.len()
                    && line[idx].text == "."
                    && line[idx + 1].kind == TokKind::Ident
                {
                    idx += 2;
                }
            }
        } else if let Some(fp) = line
            .iter()
            .position(|t| t.kind == TokKind::Ident && t.text == "func")
        {
            idx = fp + 1;
        } else {
            continue;
        }
        let mut depth = 0i32;
        while idx < line.len() {
            let t = &line[idx];
            if t.kind == TokKind::Symbol {
                match t.text.as_str() {
                    "=>" | ":" if depth == 0 => break,
                    "(" | "[" | "{" => depth += 1,
                    ")" | "]" | "}" => depth = (depth - 1).max(0),
                    _ => {}
                }
            } else if depth == 0
                && t.kind == TokKind::Ident
                && !matches!(t.text.as_str(), "where" | "own" | "func" | "in")
            {
                out.insert(t.text.as_str());
            }
            idx += 1;
        }
    }
    out
}

fn is_library_path(path: Option<&Path>) -> bool {
    let Some(p) = path else {
        return false;
    };
    p.components().any(|c| {
        matches!(
            c.as_os_str().to_str(),
            Some("std" | "stdlib")
        )
    })
}

/// Suggest cleaner, idiomatic `std/prelude` functions and methods over manual reimplementations,
/// redundant explicit imports, or raw compiler `@...` intrinsics in non-library code.
fn lint_prefer_prelude(
    source: &str,
    tokens: &[Tok],
    imports: &[ParsedImport],
    decls: &[ParsedDecl],
    is_library: bool,
    out: &mut Vec<LintDiagnostic>,
) {
    // Skip `std/prelude.sq` itself (it defines the prelude wrappers in terms of intrinsics/types).
    let is_prelude_file = decls
        .iter()
        .any(|d| d.name == "(+)" || d.name == "from" || d.name == "FromIterator");
    if is_prelude_file {
        return;
    }

    // 1. Redundant `import { collect, FromIterator } from "std/iter"` (now in prelude!)
    for imp in imports {
        if (imp.path == "std/iter" || imp.path == "./iter")
            && let ImportKind::Named { bindings, .. } = &imp.kind
            && !bindings.is_empty()
            && bindings.iter().all(|b| {
                b.original_name == b.local_name
                    && matches!(b.original_name.as_str(), "collect" | "FromIterator")
            })
        {
            out.push(LintDiagnostic {
                code: "PREFER_PRELUDE",
                severity: LintSeverity::Hint,
                tag: Some(LintTag::Unnecessary),
                start: imp.full_start,
                end: imp.full_end,
                message: "`collect` and `FromIterator` are in `std/prelude`; this `std/iter` import is unnecessary".to_string(),
                fix: Some(LintFix {
                    title: "Remove unnecessary `std/iter` import".to_string(),
                    edits: vec![LintEdit {
                        start: imp.full_start,
                        end: imp.line_end,
                        new_text: String::new(),
                    }],
                }),
            });
        }
    }

    // Without resolved bindings an occurrence elsewhere may introduce a
    // shadow (including a pattern, parameter or renamed import). Count the
    // occurrences consumed by each rewrite and decline ambiguous names.
    let uses = |name: &str| tokens.iter().filter(|t| t.kind == TokKind::Ident && t.text == name).count();
    let (min_uses, max_uses, abs_uses, clamp_uses) = (uses("min"), uses("max"), uses("abs"), uses("clamp"));
    let lines = split_token_lines(tokens);

    // Module-level container type facts for accurate `@storage.extend self <arg>` fixes.
    let mut const_storage_kinds: BTreeMap<&str, StorageExtendKind> = BTreeMap::new();
    let mut rodata_const_arrays: BTreeSet<&str> = BTreeSet::new();
    let mut type_field_storage_kinds: BTreeMap<(&str, &str), StorageExtendKind> = BTreeMap::new();
    for d in decls {
        let start_idx = tokens.partition_point(|t| t.start < d.decl_start);
        let end_idx = tokens.partition_point(|t| t.start < d.decl_end);
        let dt = &tokens[start_idx..end_idx];
        if matches!(d.kind.as_str(), "const" | "let") {
            if let Some(ci) = dt
                .iter()
                .position(|t| t.kind == TokKind::Symbol && t.text == ":")
                && let Some(kind) = classify_storage_type(dt, ci + 1)
            {
                const_storage_kinds.insert(d.name.as_str(), kind);
            }
            if d.kind == "const" {
                let has_rodata_init = dt.windows(2).any(|w| {
                    (w[0].text == "#" && w[1].text == "run")
                        || w[0].text == "#["
                        || (w[0].text == "#" && w[1].text == "[")
                });
                if has_rodata_init {
                    rodata_const_arrays.insert(d.name.as_str());
                }
            }
        } else if d.kind == "type" {
            let mut brace_depth = 0usize;
            for ti in 0..dt.len() {
                if dt[ti].kind == TokKind::Symbol {
                    match dt[ti].text.as_str() {
                        "{" => brace_depth += 1,
                        "}" => brace_depth = brace_depth.saturating_sub(1),
                        _ => {}
                    }
                } else if brace_depth > 0
                    && dt[ti].kind == TokKind::Ident
                    && ti + 2 < dt.len()
                    && dt[ti + 1].kind == TokKind::Symbol
                    && dt[ti + 1].text == ":"
                    && let Some(kind) = classify_storage_type(dt, ti + 2)
                {
                    type_field_storage_kinds.insert((d.name.as_str(), dt[ti].text.as_str()), kind);
                }
            }
        }
    }

    for decl in decls {
        if !matches!(decl.kind.as_str(), "func" | "io" | "test" | "const" | "let") {
            continue;
        }
        let decl_lines: Vec<&[Tok]> = lines
            .iter()
            .filter(|l| {
                l.first()
                    .is_some_and(|t| t.start >= decl.decl_start && t.end <= decl.decl_end)
            })
            .copied()
            .collect();
        if decl_lines.is_empty() {
            continue;
        }

        let unannotated_params = collect_unannotated_params(&decl_lines);
        let mut var_storage_kinds: BTreeMap<&str, StorageExtendKind> = const_storage_kinds.clone();
        let mut var_type_names: BTreeMap<&str, &str> = BTreeMap::new();
        for dline in &decl_lines {
            for idx in 0..dline.len() {
                if dline[idx].kind == TokKind::Ident
                    && idx > 0
                    && ((dline[idx - 1].kind == TokKind::Symbol && dline[idx - 1].text == "(")
                        || (dline[idx - 1].kind == TokKind::Ident && dline[idx - 1].text == "let"))
                    && idx + 2 < dline.len()
                    && dline[idx + 1].kind == TokKind::Symbol
                    && dline[idx + 1].text == ":"
                {
                    if let Some(kind) = classify_storage_type(dline, idx + 2) {
                        var_storage_kinds.insert(dline[idx].text.as_str(), kind);
                    } else if dline[idx + 2].kind == TokKind::Ident {
                        let ty_idx = if dline[idx + 2].text == "own" && idx + 3 < dline.len() {
                            idx + 3
                        } else {
                            idx + 2
                        };
                        if dline[ty_idx].kind == TokKind::Ident {
                            let mut tname = dline[ty_idx].text.as_str();
                            if ty_idx + 2 < dline.len()
                                && dline[ty_idx + 1].text == "."
                                && dline[ty_idx + 2].kind == TokKind::Ident
                            {
                                tname = dline[ty_idx + 2].text.as_str();
                            }
                            var_type_names.insert(dline[idx].text.as_str(), tname);
                        }
                    }
                }
            }
            if dline.len() >= 4
                && dline[0].kind == TokKind::Ident
                && matches!(dline[0].text.as_str(), "let" | "use")
                && dline[1].kind == TokKind::Ident
                && dline[2].kind == TokKind::Symbol
                && matches!(dline[2].text.as_str(), "=" | "<-" | "<~")
            {
                let v = dline[1].text.as_str();
                let rhs = &dline[3..];
                if rhs[0].text == "&"
                    || (rhs.len() >= 2 && rhs[0].text == "(" && rhs[1].text == "&")
                    || rhs.windows(2).any(|w| {
                        w[0].text == "."
                            && matches!(
                                w[1].text.as_str(),
                                "view" | "try_view" | "try_slice" | "slice_clamped"
                            )
                    })
                {
                    var_storage_kinds.insert(v, StorageExtendKind::View);
                } else if rhs[0].text == "#["
                    || (rhs.len() >= 2 && rhs[0].text == "#" && rhs[1].text == "[")
                    || (rhs.len() >= 3
                        && rhs[0].text == "Array"
                        && rhs[1].text == ".")
                    || (rhs.len() >= 2
                        && rhs[0].text == "@"
                        && matches!(rhs[1].text.as_str(), "array" | "spark" | "par_spark"))
                {
                    var_storage_kinds.insert(v, StorageExtendKind::Array);
                } else if rhs[0].text == "%[" {
                    var_storage_kinds.insert(v, StorageExtendKind::Packed);
                } else if rhs[0].text == "~[" {
                    var_storage_kinds.insert(v, StorageExtendKind::Seq);
                }
            }
        }

        for (li, line) in decl_lines.iter().enumerate() {
            if line.is_empty() {
                continue;
            }
            let indent = line[0].indent;

            // 2. Manual `min` / `max` / `abs` inline ternary:
            //    `if a < b then a else b` -> `min a b`
            //    `if a > b then a else b` -> `max a b`
            //    `if x < 0 then -x else x` -> `abs x`
            for i in 0..line.len() {
                if line[i].kind != TokKind::Ident || line[i].text != "if" {
                    continue;
                }
                // `if a <op> b then c else d` (8 tokens)
                if i + 7 < line.len()
                    && is_simple_value_tok(&line[i + 1])
                    && line[i + 2].kind == TokKind::Symbol
                    && matches!(line[i + 2].text.as_str(), "<" | "<=" | ">" | ">=")
                    && is_simple_value_tok(&line[i + 3])
                    && line[i + 4].kind == TokKind::Ident
                    && line[i + 4].text == "then"
                    && is_simple_value_tok(&line[i + 5])
                    && line[i + 6].kind == TokKind::Ident
                    && line[i + 6].text == "else"
                    && is_simple_value_tok(&line[i + 7])
                    && line.get(i + 8).is_none_or(|t| matches!(t.text.as_str(), ")" | "]" | "}" | ","))
                {
                    let a = &line[i + 1].text;
                    let b = &line[i + 3].text;
                    // Both comparison strictness and branch order determine
                    // which signed zero or NaN survives.
                    let replacement = match line[i + 2].text.as_str() {
                        "<" if min_uses == 0 && line[i + 5].text == *a && line[i + 7].text == *b => Some(("min", format!("min {a} {b}"))),
                        ">" if max_uses == 0 && line[i + 5].text == *a && line[i + 7].text == *b => Some(("max", format!("max {a} {b}"))),
                        _ => None,
                    };
                    if let Some((fn_name, repl)) = replacement {
                        out.push(LintDiagnostic {
                            code: "PREFER_PRELUDE",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[i].start,
                            end: line[i + 7].end,
                            message: format!(
                                "Prefer prelude `{fn_name}` (`{repl}`) over manual comparison conditional"
                            ),
                            fix: Some(LintFix {
                                title: format!("Replace with `{repl}`"),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[i + 7].end,
                                    new_text: repl,
                                }],
                            }),
                        });
                    }
                }

                // `if x < 0 then -x else x` (9 tokens) or `if x >= 0 then x else -x` (9 tokens)
                if i + 8 < line.len()
                    && line[i + 1].kind == TokKind::Ident
                    && line[i + 2].kind == TokKind::Symbol
                    && is_any_zero_lit(&line[i + 3])
                    && line[i + 4].kind == TokKind::Ident
                    && line[i + 4].text == "then"
                {
                    let x = &line[i + 1].text;
                    let op = line[i + 2].text.as_str();
                    let is_lt_zero = matches!(op, "<" | "<=")
                        && line[i + 5].kind == TokKind::Symbol
                        && line[i + 5].text == "-"
                        && line[i + 6].kind == TokKind::Ident
                        && &line[i + 6].text == x
                        && line[i + 7].kind == TokKind::Ident
                        && line[i + 7].text == "else"
                        && line[i + 8].kind == TokKind::Ident
                        && &line[i + 8].text == x;
                    let is_ge_zero = matches!(op, ">" | ">=")
                        && line[i + 5].kind == TokKind::Ident
                        && &line[i + 5].text == x
                        && line[i + 6].kind == TokKind::Ident
                        && line[i + 6].text == "else"
                        && line[i + 7].kind == TokKind::Symbol
                        && line[i + 7].text == "-"
                        && line[i + 8].kind == TokKind::Ident
                        && &line[i + 8].text == x;
                    if (is_lt_zero || is_ge_zero) && abs_uses == 0
                        && matches!(var_type_names.get(x.as_str()), Some(&("I8" | "I16" | "I32" | "I64")))
                        && line.get(i + 9).is_none_or(|t| matches!(t.text.as_str(), ")" | "]" | "}" | ","))
                    {
                        out.push(LintDiagnostic {
                            code: "PREFER_PRELUDE",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[i].start,
                            end: line[i + 8].end,
                            message: format!("Prefer prelude `abs {x}` over manual sign conditional"),
                            fix: Some(LintFix {
                                title: format!("Replace with `abs {x}`"),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[i + 8].end,
                                    new_text: format!("abs {x}"),
                                }],
                            }),
                        });
                    }
                }
            }

            // Match the exact operand order in the prelude clamp body.
            for i in 0..line.len().saturating_sub(6) {
                if line[i].kind == TokKind::Ident
                    && matches!(line[i].text.as_str(), "min" | "max")
                    && is_simple_value_tok(&line[i + 1])
                    && line[i + 2].kind == TokKind::Symbol
                    && line[i + 2].text == "("
                    && line[i + 3].kind == TokKind::Ident
                    && is_simple_value_tok(&line[i + 4])
                    && is_simple_value_tok(&line[i + 5])
                    && line[i + 6].kind == TokKind::Symbol
                    && line[i + 6].text == ")"
                {
                    if line[i + 1].text == "self"
                        || line[i + 4].text == "self"
                        || line[i + 5].text == "self"
                    {
                        continue;
                    }
                    if line[i].text != "min" || line[i + 3].text != "max"
                        || min_uses != 1 || max_uses != 1 || clamp_uses != 0
                    {
                        continue;
                    }
                    let (lo, hi, v) = (&line[i + 4].text, &line[i + 1].text, &line[i + 5].text);
                    let repl = format!("clamp {lo} {hi} {v}");
                    out.push(LintDiagnostic {
                        code: "PREFER_PRELUDE",
                        severity: LintSeverity::Hint,
                        tag: None,
                        start: line[i].start,
                        end: line[i + 6].end,
                        message: format!("Prefer prelude `clamp` (`{repl}`) over nested `min`/`max`"),
                        fix: Some(LintFix {
                            title: format!("Replace with `{repl}`"),
                            edits: vec![LintEdit {
                                start: line[i].start,
                                end: line[i + 6].end,
                                new_text: repl,
                            }],
                        }),
                    });
                }
            }

            // 4. Manual `identity` (`func x => x`) and `always` (`func _ => val`) lambdas
            for i in 0..line.len().saturating_sub(3) {
                if i > 0
                    && line[i].kind == TokKind::Ident
                    && line[i].text == "func"
                    && line[i + 1].kind == TokKind::Ident
                    && line[i + 2].kind == TokKind::Symbol
                    && line[i + 2].text == "=>"
                    && is_simple_value_tok(&line[i + 3])
                    && !line.get(i + 4).is_some_and(|t| {
                        !(t.kind == TokKind::Symbol && matches!(t.text.as_str(), ")" | "," | "]" | "}"))
                    })
                {
                    let param = &line[i + 1].text;
                    let body = &line[i + 3].text;
                    if param != "_" && param == body {
                        out.push(LintDiagnostic {
                            code: "PREFER_PRELUDE",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[i].start,
                            end: line[i + 3].end,
                            message: format!(
                                "Prefer prelude `identity` over `func {param} => {body}`"
                            ),
                            fix: Some(LintFix {
                                title: "Replace with `identity`".to_string(),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[i + 3].end,
                                    new_text: "identity".to_string(),
                                }],
                            }),
                        });
                    } else if param == "_" {
                        out.push(LintDiagnostic {
                            code: "PREFER_PRELUDE",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[i].start,
                            end: line[i + 3].end,
                            message: format!(
                                "Prefer prelude `always {body}` over `func _ => {body}`"
                            ),
                            fix: Some(LintFix {
                                title: format!("Replace with `always {body}`"),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[i + 3].end,
                                    new_text: format!("always {body}"),
                                }],
                            }),
                        });
                    }
                }
            }

            // 5. Explicit `let x: U64 = U64.from y` -> `let x: U64 = from y`
            if line.len() >= 9
                && line[0].kind == TokKind::Ident
                && line[0].text == "let"
                && line[1].kind == TokKind::Ident
                && line[2].text == ":"
                && line[3].kind == TokKind::Ident
                && line[4].text == "="
                && line[5].kind == TokKind::Ident
                && line[5].text == line[3].text
                && line[6].text == "."
                && line[7].kind == TokKind::Ident
                && line[7].text == "from"
            {
                let ty = &line[3].text;
                out.push(LintDiagnostic {
                    code: "PREFER_PRELUDE",
                    severity: LintSeverity::Hint,
                    tag: None,
                    start: line[5].start,
                    end: line[7].end,
                    message: format!(
                        "Expected type `{ty}` is already annotated; prefer prelude `from` over `{ty}.from`"
                    ),
                    fix: Some(LintFix {
                        title: "Replace with prelude `from`".to_string(),
                        edits: vec![LintEdit {
                            start: line[5].start,
                            end: line[7].end,
                            new_text: "from".to_string(),
                        }],
                    }),
                });
            }

            // 6. Type-qualified helpers that have unqualified prelude aliases:
            //    `Bool.not` -> `not`, `F32.sqrt`/`floor`/`ceil`/`trunc`/`sin`/`cos`/`tan`/`sin_cos`/`abs`/`min`/`max`/`clamp`/`square`/`wrap`/`lerp_angle`/`is_finite`,
            //    `U8`/`U32`/`I32`/`U64`/`I64`/`F64` `.abs` -> `abs`, `F64.square` -> `square`
            for i in 0..line.len().saturating_sub(2) {
                if line[i].kind == TokKind::Ident
                    && line[i + 1].kind == TokKind::Symbol
                    && line[i + 1].text == "."
                    && line[i + 2].kind == TokKind::Ident
                    // Skip declarations (`func F32.foo ...` or `const F32.foo = ...`)
                    && !(i > 0 && matches!(line[i - 1].text.as_str(), "func" | "const" | "io"))
                {
                    let ns = line[i].text.as_str();
                    let mem = line[i + 2].text.as_str();
                    let prelude_alias = match (ns, mem) {
                        ("Bool", "not") => Some("not"),
                        (
                            "F32",
                            "abs" | "min" | "max" | "clamp" | "square" | "sqrt" | "floor" | "ceil"
                            | "trunc" | "sin" | "cos" | "tan" | "sin_cos" | "wrap" | "lerp_angle"
                            | "is_finite",
                        ) => Some(mem),
                        ("U8" | "U32" | "I32" | "U64" | "I64" | "F64", "abs") => Some("abs"),
                        ("F64", "square") => Some("square"),
                        _ => None,
                    };
                    if let Some(alias) = prelude_alias {
                        out.push(LintDiagnostic {
                            code: "PREFER_PRELUDE",
                            severity: LintSeverity::Hint,
                            tag: None,
                            start: line[i].start,
                            end: line[i + 2].end,
                            message: format!(
                                "Prefer prelude `{alias}` over `{ns}.{mem}`"
                            ),
                            fix: Some(LintFix {
                                title: format!("Replace `{ns}.{mem}` with `{alias}`"),
                                edits: vec![LintEdit {
                                    start: line[i].start,
                                    end: line[i + 2].end,
                                    new_text: alias.to_string(),
                                }],
                            }),
                        });
                    }
                }
            }

            // 7. Prefer a known prelude or language equivalent for an intrinsic.
            if !is_library {
                for i in 0..line.len().saturating_sub(1) {
                    if line[i].kind != TokKind::Symbol
                        || line[i].text != "@"
                        || line[i + 1].kind != TokKind::Ident
                    {
                        continue;
                    }
                    // Bare intrinsic (`@panic`, `@hole`, `@pipe`, etc.) vs namespaced (`@ns.op`)
                    let is_namespaced = i + 3 < line.len()
                        && line[i + 2].kind == TokKind::Symbol
                        && line[i + 2].text == "."
                        && line[i + 3].kind == TokKind::Ident;

                    if !is_namespaced {
                        let name = line[i + 1].text.as_str();
                        if name == "pipe"
                            && i + 3 < line.len()
                            && is_simple_value_tok(&line[i + 2])
                            && is_simple_value_tok(&line[i + 3])
                        {
                            let a = &line[i + 2].text;
                            let f = &line[i + 3].text;
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: line[i + 3].end,
                                message: format!(
                                    "Avoid raw intrinsic `@pipe` in non-library code; use `{a} |> {f}` instead"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{a} |> {f}`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: line[i + 3].end,
                                        new_text: format!("{a} |> {f}"),
                                    }],
                                }),
                            });
                        }
                        continue;
                    }

                    let ns = line[i + 1].text.as_str();
                    let op = line[i + 3].text.as_str();
                    let intr_end = line[i + 3].end;
                    let arg1 = line.get(i + 4);
                    let arg2 = line.get(i + 5);

                    // Storage & array intrinsics
                    match (ns, op) {
                        ("array" | "storage", "length")
                            if arg1.is_some_and(|a| a.kind == TokKind::Ident) =>
                        {
                            let a = arg1.unwrap();
                            let xs = &a.text;
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: a.end,
                                message: format!(
                                    "Avoid raw intrinsic `@{ns}.length` in non-library code; use `{xs}.length`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{xs}.length`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: a.end,
                                        new_text: format!("{xs}.length"),
                                    }],
                                }),
                            });
                        }
                        ("storage", "reverse" | "split" | "slice" | "view")
                            if arg1.is_some_and(|a| a.kind == TokKind::Ident) =>
                        {
                            let a = arg1.unwrap();
                            let xs = &a.text;
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: a.end,
                                message: format!(
                                    "Avoid raw intrinsic `@storage.{op}` in non-library code; use `{xs}.{op}`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{xs}.{op}`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: a.end,
                                        new_text: format!("{xs}.{op}"),
                                    }],
                                }),
                            });
                        }
                        ("array", "get")
                            if arg1.is_some_and(|a| a.kind == TokKind::Ident)
                                && arg2.is_some_and(is_simple_value_tok) =>
                        {
                            let xs = &arg1.unwrap().text;
                            let idx = arg2.unwrap();
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: idx.end,
                                message: format!(
                                    "Avoid raw intrinsic `@array.get` in non-library code; use `{xs}.at {}`",
                                    idx.text
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{xs}.at {}`", idx.text),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: idx.end,
                                        new_text: format!("{xs}.at {}", idx.text),
                                    }],
                                }),
                            });
                        }
                        ("array", "fill" | "slice" | "concat") => {
                            let prelude_fn = match op {
                                "fill" => "Array.create",
                                "slice" => "Array.slice",
                                "concat" => "Array.concat",
                                _ => unreachable!(),
                            };
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: intr_end,
                                message: format!(
                                    "Avoid raw intrinsic `@array.{op}` in non-library code; use prelude `{prelude_fn}`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{prelude_fn}`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: intr_end,
                                        new_text: prelude_fn.to_string(),
                                    }],
                                }),
                            });
                        }
                        ("storage", "extend")
                            if arg1.is_some_and(|a| a.kind == TokKind::Ident && a.text == "self") =>
                        {
                            let a = arg1.unwrap();
                            let rest = &line[i + 5..];
                            let mut skip_polymorphic = false;
                            let detected_kind: Option<StorageExtendKind> = if rest.is_empty() {
                                None
                            } else if rest[0].text == "&"
                                || (rest.len() >= 2 && rest[0].text == "(" && rest[1].text == "&")
                            {
                                Some(StorageExtendKind::View)
                            } else if rest[0].text == "#["
                                || (rest.len() >= 2 && rest[0].text == "#" && rest[1].text == "[")
                            {
                                Some(StorageExtendKind::Array)
                            } else if rest[0].text == "%[" {
                                Some(StorageExtendKind::Packed)
                            } else if rest[0].text == "~[" {
                                Some(StorageExtendKind::Seq)
                            } else if rest[0].kind == TokKind::Ident {
                                let name = rest[0].text.as_str();
                                if rest.len() >= 2 && rest[1].text == "[" {
                                    if var_storage_kinds.get(name)
                                        == Some(&StorageExtendKind::ArrayOfViews)
                                    {
                                        Some(StorageExtendKind::View)
                                    } else {
                                        None
                                    }
                                } else if rest.len() >= 3
                                    && rest[1].text == "."
                                    && rest[2].kind == TokKind::Ident
                                {
                                    var_type_names
                                        .get(name)
                                        .and_then(|ty| {
                                            type_field_storage_kinds
                                                .get(&(*ty, rest[2].text.as_str()))
                                                .copied()
                                        })
                                        .filter(|k| *k != StorageExtendKind::ArrayOfViews)
                                } else if rodata_const_arrays.contains(name) {
                                    // `compiler-goose` only lowers direct `@storage.extend dst rodata_const`
                                    // via zero-copy `emitExtendFromRodata`; wrapping in `self.extend` forces
                                    // heap materialization on every append.
                                    skip_polymorphic = true;
                                    None
                                } else if let Some(&k) = var_storage_kinds.get(name) {
                                    if k == StorageExtendKind::ArrayOfViews {
                                        Some(StorageExtendKind::Array)
                                    } else {
                                        Some(k)
                                    }
                                } else if unannotated_params.contains(name) {
                                    skip_polymorphic = true;
                                    None
                                } else {
                                    None
                                }
                            } else {
                                None
                            };

                            if !skip_polymorphic {
                                let method = match detected_kind {
                                    Some(StorageExtendKind::Array) => Some("extend"),
                                    Some(StorageExtendKind::View) => Some("extend_view"),
                                    Some(StorageExtendKind::Packed) => Some("extend_packed"),
                                    Some(StorageExtendKind::Seq) => Some("extend_seq"),
                                    Some(StorageExtendKind::ArrayOfViews) | None => None,
                                };
                                if let Some(m) = method {
                                    out.push(LintDiagnostic {
                                        code: "RAW_INTRINSIC",
                                        severity: LintSeverity::Warning,
                                        tag: None,
                                        start: line[i].start,
                                        end: a.end,
                                        message: format!(
                                            "Avoid raw intrinsic `@storage.extend self` in non-library code; use `self.{m}`"
                                        ),
                                        fix: Some(LintFix {
                                            title: format!("Replace with `self.{m}`"),
                                            edits: vec![LintEdit {
                                                start: line[i].start,
                                                end: a.end,
                                                new_text: format!("self.{m}"),
                                            }],
                                        }),
                                    });
                                } else {
                                    out.push(LintDiagnostic {
                                        code: "RAW_INTRINSIC",
                                        severity: LintSeverity::Warning,
                                        tag: None,
                                        start: line[i].start,
                                        end: a.end,
                                        message: "Avoid raw intrinsic `@storage.extend self` in non-library code; use `self.extend`, `self.extend_view`, `self.extend_packed`, or `self.extend_seq`".to_string(),
                                        fix: None,
                                    });
                                }
                            }
                        }
                        (
                            "storage",
                            "push" | "reserve" | "truncate" | "push_front" | "insert",
                        ) if arg1.is_some_and(|a| a.kind == TokKind::Ident && a.text == "self") => {
                            let a = arg1.unwrap();
                            // A raw intrinsic can be polymorphic even when its
                            // prelude method is not. Only offer edits for known
                            // receivers on the same rebinding statement.
                            let receiver = find_rebind_in_slice(line).and_then(|(root, assign)| {
                                let name = line[root].text.as_str();
                                match &line[root + 1..assign] {
                                    [] => var_storage_kinds.get(name).copied(),
                                    [dot, field] if dot.text == "." => {
                                        let ty = var_type_names.get(name)?;
                                        type_field_storage_kinds
                                            .get(&(*ty, field.text.as_str()))
                                            .copied()
                                    }
                                    _ => None,
                                }
                            });
                            let known = match receiver {
                                Some(
                                    StorageExtendKind::Array | StorageExtendKind::ArrayOfViews,
                                ) => {
                                    matches!(op, "push" | "reserve" | "truncate")
                                }
                                Some(StorageExtendKind::Packed) => matches!(op, "push" | "reserve"),
                                Some(StorageExtendKind::Seq) => op != "truncate",
                                Some(StorageExtendKind::View) | None => false,
                            };
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: if known {
                                    LintSeverity::Warning
                                } else {
                                    LintSeverity::Hint
                                },
                                tag: None,
                                start: line[i].start,
                                end: a.end,
                                message: if known {
                                    format!("Use `self.{op}` for this storage update")
                                } else {
                                    format!("Use `self.{op}` if the receiver supports it")
                                },
                                fix: known.then(|| LintFix {
                                    title: format!("Replace with `self.{op}`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: a.end,
                                        new_text: format!("self.{op}"),
                                    }],
                                }),
                            });
                        }
                        ("storage", "repeat" | "ramp" | "from_frozen") => {
                            let prelude_fn = match op {
                                "repeat" => "Seq.repeat",
                                "ramp" => "Seq.ramp",
                                "from_frozen" => "Seq.from_frozen_array",
                                _ => unreachable!(),
                            };
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: intr_end,
                                message: format!(
                                    "Avoid raw intrinsic `@storage.{op}` in non-library code; use prelude `{prelude_fn}`"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{prelude_fn}`"),
                                    edits: vec![LintEdit {
                                        start: line[i].start,
                                        end: intr_end,
                                        new_text: prelude_fn.to_string(),
                                    }],
                                }),
                            });
                        }
                        ("storage", "with_capacity") => {
                            out.push(LintDiagnostic {
                                code: "RAW_INTRINSIC",
                                severity: LintSeverity::Warning,
                                tag: None,
                                start: line[i].start,
                                end: intr_end,
                                message: "Use prelude `Array.with_capacity`, `Packed.with_capacity`, or `Seq.with_capacity` for `@storage.with_capacity`".to_string(),
                                fix: None,
                            });
                        }
                        // Scalar binary ops -> operators (`+`, `-`, `*`, etc.)
                        ("u8" | "u32" | "i32" | "u64" | "i64" | "f32" | "f64", _) => {
                            let bin_sym = match op {
                                "add" => Some("+"),
                                "sub" => Some("-"),
                                "mul" => Some("*"),
                                "div" => Some("/"),
                                "rem" => Some("%"),
                                "bit_and" => Some("&"),
                                "bit_or" => Some("|"),
                                "bit_xor" => Some("^"),
                                "shl" => Some("<<"),
                                "shr" => Some(">>"),
                                "eq" => Some("=="),
                                "ne" => Some("!="),
                                "lt" => Some("<"),
                                "le" => Some("<="),
                                "gt" => Some(">"),
                                "ge" => Some(">="),
                                _ => None,
                            };
                            if let Some(sym) = bin_sym
                                && arg1.is_some_and(is_simple_value_tok)
                                && arg2.is_some_and(is_simple_value_tok)
                            {
                                let a = &arg1.unwrap().text;
                                let b = arg2.unwrap();
                                out.push(LintDiagnostic {
                                    code: "RAW_INTRINSIC",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: line[i].start,
                                    end: b.end,
                                    message: format!(
                                        "Avoid raw intrinsic `@{ns}.{op}` in non-library code; use operator `{a} {sym} {}`",
                                        b.text
                                    ),
                                    fix: Some(LintFix {
                                        title: format!("Replace with `{a} {sym} {}`", b.text),
                                        edits: vec![LintEdit {
                                            start: line[i].start,
                                            end: b.end,
                                            new_text: format!("{a} {sym} {}", b.text),
                                        }],
                                    }),
                                });
                            } else if op == "abs" {
                                out.push(LintDiagnostic {
                                    code: "RAW_INTRINSIC",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: line[i].start,
                                    end: intr_end,
                                    message: format!(
                                        "Avoid raw intrinsic `@{ns}.abs` in non-library code; use prelude `abs`"
                                    ),
                                    fix: Some(LintFix {
                                        title: "Replace with `abs`".to_string(),
                                        edits: vec![LintEdit {
                                            start: line[i].start,
                                            end: intr_end,
                                            new_text: "abs".to_string(),
                                        }],
                                    }),
                                });
                            } else if op == "bit_not" {
                                out.push(LintDiagnostic {
                                    code: "RAW_INTRINSIC",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: line[i].start,
                                    end: intr_end,
                                    message: format!(
                                        "Avoid raw intrinsic `@{ns}.bit_not` in non-library code; use prelude `bit_not`"
                                    ),
                                    fix: Some(LintFix {
                                        title: "Replace with `bit_not`".to_string(),
                                        edits: vec![LintEdit {
                                            start: line[i].start,
                                            end: intr_end,
                                            new_text: "bit_not".to_string(),
                                        }],
                                    }),
                                });
                            } else if ns == "f32"
                                && matches!(op, "sqrt" | "floor" | "ceil" | "trunc")
                            {
                                out.push(LintDiagnostic {
                                    code: "RAW_INTRINSIC",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: line[i].start,
                                    end: intr_end,
                                    message: format!(
                                        "Avoid raw intrinsic `@f32.{op}` in non-library code; use prelude `{op}`"
                                    ),
                                    fix: Some(LintFix {
                                        title: format!("Replace with `{op}`"),
                                        edits: vec![LintEdit {
                                            start: line[i].start,
                                            end: intr_end,
                                            new_text: op.to_string(),
                                        }],
                                    }),
                                });
                            } else if op.starts_with("to_")
                                && matches!(
                                    op,
                                    "to_u8" | "to_u32" | "to_i32" | "to_u64" | "to_i64" | "to_f32" | "to_f64"
                                )
                                && arg1.is_some_and(|a| a.kind == TokKind::Ident)
                            {
                                let a = arg1.unwrap();
                                out.push(LintDiagnostic {
                                    code: "RAW_INTRINSIC",
                                    severity: LintSeverity::Warning,
                                    tag: None,
                                    start: line[i].start,
                                    end: a.end,
                                    message: format!(
                                        "Avoid raw intrinsic `@{ns}.{op}` in non-library code; use `{}.{op}` or prelude `from {}`",
                                        a.text, a.text
                                    ),
                                    fix: Some(LintFix {
                                        title: format!("Replace with `{}.{op}`", a.text),
                                        edits: vec![LintEdit {
                                            start: line[i].start,
                                            end: a.end,
                                            new_text: format!("{}.{op}", a.text),
                                        }],
                                    }),
                                });
                            }
                        }
                        _ => {}
                    }
                }
            }

            // 8. Manual `collect` loop:
            //    `let out: #[T] = #[]` (or `%[T] = %[]` or `~[T] = ~[]`)
            //    `for x in src:` (not a range `..` and not `ever`)
            //      `out := self.push x` (or `out := @storage.push self x` or `@storage.push out x`)
            if li + 2 < decl_lines.len()
                && line.len() >= 7
                && line[0].kind == TokKind::Ident
                && line[0].text == "let"
                && line[1].kind == TokKind::Ident
                && line[2].text == ":"
                && let Some(eq_idx) = line.iter().position(|t| t.text == "=")
                && eq_idx + 2 < line.len()
                && matches!(line[eq_idx + 1].text.as_str(), "#[" | "%[" | "~[")
                && line[eq_idx + 2].text == "]"
                && eq_idx + 3 == line.len()
            {
                let out_name = &line[1].text;
                let for_line = decl_lines[li + 1];
                let body_line = decl_lines[li + 2];
                let after_body_exits = li + 3 >= decl_lines.len()
                    || decl_lines[li + 3][0].indent <= indent;
                if after_body_exits
                    && for_line.len() >= 5
                    && for_line[0].indent == indent
                    && for_line[0].kind == TokKind::Ident
                    && for_line[0].text == "for"
                    && for_line[1].kind == TokKind::Ident
                    && for_line[2].kind == TokKind::Ident
                    && for_line[2].text == "in"
                    && for_line.last().is_some_and(|t| t.text == ":")
                    && body_line[0].indent > indent
                {
                    let item_var = &for_line[1].text;
                    let src_toks = &for_line[3..for_line.len() - 1];
                    let is_range = src_toks
                        .iter()
                        .any(|t| matches!(t.text.as_str(), ".." | "..=" | "..<"));
                    if !src_toks.is_empty() && !is_range {
                        let is_direct_push = (body_line.len() == 6
                            && body_line[0].text == *out_name
                            && body_line[1].text == ":="
                            && body_line[2].text == "self"
                            && body_line[3].text == "."
                            && body_line[4].text == "push"
                            && body_line[5].text == *item_var)
                            || (body_line.len() == 8
                                && body_line[0].text == *out_name
                                && body_line[1].text == ":="
                                && body_line[2].text == "@"
                                && body_line[3].text == "storage"
                                && body_line[4].text == "."
                                && body_line[5].text == "push"
                                && body_line[6].text == "self"
                                && body_line[7].text == *item_var)
                            || (body_line.len() == 6
                                && body_line[0].text == "@"
                                && body_line[1].text == "storage"
                                && body_line[2].text == "."
                                && body_line[3].text == "push"
                                && body_line[4].text == *out_name
                                && body_line[5].text == *item_var);

                        if is_direct_push {
                            let lhs_prefix = source[line[0].start..line[eq_idx].end].trim();
                            let src_expr =
                                source[src_toks[0].start..src_toks.last().unwrap().end].trim();
                            let arg = format_curried_arg(src_expr);
                            let repl = format!("{lhs_prefix} collect {arg}");
                            out.push(LintDiagnostic {
                                code: "PREFER_PRELUDE",
                                severity: LintSeverity::Hint,
                                tag: None,
                                start: line[0].start,
                                end: body_line.last().unwrap().end,
                                message: format!(
                                    "Manual push loop can be replaced with prelude `collect` (`{repl}`)"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace loop with `{repl}`"),
                                    edits: vec![LintEdit {
                                        start: line[0].start,
                                        end: body_line.last().unwrap().end,
                                        new_text: repl,
                                    }],
                                }),
                            });
                        }
                    }
                }
            }

            // 9. Manual 2-arm `case` over `Maybe` / `Result` -> prelude `Maybe.*` / `Result.*`
            if let Some(case_idx) = line
                .iter()
                .position(|t| t.kind == TokKind::Ident && t.text == "case")
                && line
                    .last()
                    .is_some_and(|t| t.kind == TokKind::Ident && t.text == "of")
                && case_idx + 2 < line.len()
                && li + 2 < decl_lines.len()
            {
                let arm1 = decl_lines[li + 1];
                let arm2 = decl_lines[li + 2];
                let arm_indent = arm1[0].indent;
                let exactly_two_arms = arm_indent > indent
                    && arm2[0].indent == arm_indent
                    && (li + 3 >= decl_lines.len() || decl_lines[li + 3][0].indent <= indent);

                if exactly_two_arms
                    && let Some(a1_arrow) = arm1.iter().position(|t| t.text == "=>")
                    && let Some(a2_arrow) = arm2.iter().position(|t| t.text == "=>")
                    && a1_arrow + 1 < arm1.len()
                    && a2_arrow + 1 < arm2.len()
                {
                    let p1 = &arm1[..a1_arrow];
                    let b1 = &arm1[a1_arrow + 1..];
                    let p2 = &arm2[..a2_arrow];
                    let b2 = &arm2[a2_arrow + 1..];
                    let has_return = b1.iter().any(|t| t.text == "return")
                        || b2.iter().any(|t| t.text == "return");
                    if !has_return {
                        let scrut_toks = &line[case_idx + 1..line.len() - 1];
                        let scrut_src =
                            source[scrut_toks[0].start..scrut_toks.last().unwrap().end].trim();
                        let scrut_arg = format_curried_arg(scrut_src);

                        fn is_ctor_pat<'a>(p: &'a [Tok], ctor: &str) -> Option<Option<&'a str>> {
                            if p.len() == 2 && p[0].text == "$" && p[1].text == ctor {
                                Some(None)
                            } else if p.len() == 3
                                && p[0].text == "$"
                                && p[1].text == ctor
                                && p[2].kind == TokKind::Ident
                            {
                                Some(Some(p[2].text.as_str()))
                            } else {
                                None
                            }
                        }

                        // Pair up ($Just v, body_some) and ($Nothing, body_nothing) in either order
                        let maybe_pair = if let (Some(Some(v)), Some(None)) =
                            (is_ctor_pat(p1, "Just"), is_ctor_pat(p2, "Nothing"))
                        {
                            Some((v, b1, b2))
                        } else if let (Some(None), Some(Some(v))) =
                            (is_ctor_pat(p1, "Nothing"), is_ctor_pat(p2, "Just"))
                        {
                            Some((v, b2, b1))
                        } else {
                            None
                        };

                        let mut suggestion: Option<(&str, String)> = None;

                        if let Some((v, b_some, b_none)) = maybe_pair {
                            if b_some.len() == 1
                                && b_some[0].text == "true"
                                && b_none.len() == 1
                                && b_none[0].text == "false"
                            {
                                suggestion =
                                    Some(("Maybe.is_some", format!("Maybe.is_some {scrut_arg}")));
                            } else if b_some.len() == 1
                                && b_some[0].text == "false"
                                && b_none.len() == 1
                                && b_none[0].text == "true"
                            {
                                suggestion = Some((
                                    "Maybe.is_none",
                                    format!("Maybe.is_none {scrut_arg}"),
                                ));
                            } else if v != "_" && b_some.len() == 1 && b_some[0].text == v {
                                if b_none.len() == 2
                                    && b_none[0].text == "$"
                                    && b_none[1].text == "Nothing"
                                {
                                    suggestion = Some((
                                        "Maybe.flatten",
                                        format!("Maybe.flatten {scrut_arg}"),
                                    ));
                                } else {
                                    let fb =
                                        source[b_none[0].start..b_none.last().unwrap().end].trim();
                                    if is_expensive_fallback_expr(b_none) {
                                        suggestion = Some((
                                            "Maybe.unwrap_or_else",
                                            format!(
                                                "Maybe.unwrap_or_else (func () => {fb}) {scrut_arg}"
                                            ),
                                        ));
                                    } else {
                                        let fb_arg = format_curried_arg(fb);
                                        suggestion = Some((
                                            "Maybe.unwrap_or",
                                            format!("Maybe.unwrap_or {fb_arg} {scrut_arg}"),
                                        ));
                                    }
                                }
                            } else if v != "_"
                                && b_some.len() == 3
                                && b_some[0].text == "$"
                                && b_some[1].text == "Ok"
                                && b_some[2].text == v
                                && b_none.len() >= 3
                                && b_none[0].text == "$"
                                && b_none[1].text == "Err"
                            {
                                let err_src =
                                    source[b_none[2].start..b_none.last().unwrap().end].trim();
                                let err_arg = format_curried_arg(err_src);
                                suggestion = Some((
                                    "Maybe.to_result",
                                    format!("Maybe.to_result {err_arg} {scrut_arg}"),
                                ));
                            } else if v != "_"
                                && b_none.len() == 2
                                && b_none[0].text == "$"
                                && b_none[1].text == "Nothing"
                                && b_some.len() == 6
                                && b_some[0].text == "$"
                                && b_some[1].text == "Just"
                                && b_some[2].text == "("
                                && b_some[3].kind == TokKind::Ident
                                && b_some[4].text == v
                                && b_some[5].text == ")"
                            {
                                let f_name = &b_some[3].text;
                                suggestion = Some((
                                    "Maybe.map",
                                    format!("Maybe.map {f_name} {scrut_arg}"),
                                ));
                            }
                        }

                        // Result 2-arm patterns: `Result.unwrap_or`, `Result.to_maybe`
                        let result_pair = if let (Some(Some(v)), Some(Some(e))) =
                            (is_ctor_pat(p1, "Ok"), is_ctor_pat(p2, "Err"))
                        {
                            Some((v, e, b1, b2))
                        } else if let (Some(Some(e)), Some(Some(v))) =
                            (is_ctor_pat(p1, "Err"), is_ctor_pat(p2, "Ok"))
                        {
                            Some((v, e, b2, b1))
                        } else {
                            None
                        };
                        if suggestion.is_none()
                            && let Some((v, e, b_ok, b_err)) = result_pair
                            && v != "_"
                            && e == "_"
                        {
                            if b_ok.len() == 1 && b_ok[0].text == v {
                                let fb = source[b_err[0].start..b_err.last().unwrap().end].trim();
                                if is_expensive_fallback_expr(b_err) {
                                    suggestion = Some((
                                        "Result.unwrap_or_else",
                                        format!(
                                            "Result.unwrap_or_else (func () => {fb}) {scrut_arg}"
                                        ),
                                    ));
                                } else {
                                    let fb_arg = format_curried_arg(fb);
                                    suggestion = Some((
                                        "Result.unwrap_or",
                                        format!("Result.unwrap_or {fb_arg} {scrut_arg}"),
                                    ));
                                }
                            } else if b_ok.len() == 3
                                && b_ok[0].text == "$"
                                && b_ok[1].text == "Just"
                                && b_ok[2].text == v
                                && b_err.len() == 2
                                && b_err[0].text == "$"
                                && b_err[1].text == "Nothing"
                            {
                                suggestion = Some((
                                    "Result.to_maybe",
                                    format!("Result.to_maybe {scrut_arg}"),
                                ));
                            }
                        }

                        if let Some((helper, repl)) = suggestion {
                            out.push(LintDiagnostic {
                                code: "PREFER_PRELUDE",
                                severity: LintSeverity::Hint,
                                tag: None,
                                start: line[case_idx].start,
                                end: arm2.last().unwrap().end,
                                message: format!(
                                    "Prefer prelude `{helper}` (`{repl}`) over manual `case` expression"
                                ),
                                fix: Some(LintFix {
                                    title: format!("Replace with `{repl}`"),
                                    edits: vec![LintEdit {
                                        start: line[case_idx].start,
                                        end: arm2.last().unwrap().end,
                                        new_text: repl,
                                    }],
                                }),
                            });
                        }
                    }
                }
            }
        }
    }
}

/// Run all static lint passes on a single Squid source file.
#[cfg(test)]
pub fn lint_source(source: &str) -> Vec<LintDiagnostic> {
    lint_source_with_path(source, None)
}

/// Run all static lint passes with an optional file path (used to distinguish `std/` library
/// modules from normal application code for rules like `RAW_INTRINSIC`).
pub fn lint_source_with_path(source: &str, path: Option<&Path>) -> Vec<LintDiagnostic> {
    let tokens = lex_source(source);
    let imports = parse_imports(source, &tokens);
    let decls = parse_declarations(source, &tokens);
    let is_library = is_library_path(path);
    let mut out = Vec::new();

    for pair in tokens.windows(2) {
        let [sigil, name] = pair else { continue };
        if sigil.text == "@" && name.text == "todo" && sigil.end == name.start {
            out.push(LintDiagnostic {
                code: "UNFINISHED_TODO",
                severity: LintSeverity::Warning,
                tag: None,
                start: sigil.start,
                end: name.end,
                message: "Replace `@todo` with an implementation before this branch runs".into(),
                fix: None,
            });
        }
    }

    let mut suppressed_unused_for_spans: Vec<(usize, usize)> = Vec::new();
    lint_imports(source, &tokens, &imports, &mut out);
    lint_function_bodies(&tokens, &decls, &mut out);
    lint_loop_element_rebinds(&tokens, &decls, &mut out, &mut suppressed_unused_for_spans);
    if !suppressed_unused_for_spans.is_empty() {
        out.retain(|d| {
            !(d.code == "UNUSED_LOCAL"
                && suppressed_unused_for_spans.contains(&(d.start, d.end)))
        });
    }
    lint_reachability(&tokens, &decls, &mut out);
    lint_simplifications(source, &tokens, &mut out);
    lint_expressions(source, &tokens, &decls, &mut out);
    lint_statements_and_idioms(source, &tokens, &imports, &decls, &mut out);
    lint_optimizations(source, &tokens, &imports, &decls, &mut out);
    lint_prefer_prelude(source, &tokens, &imports, &decls, is_library, &mut out);

    out.sort_by_key(|d| (d.start, d.end, d.code));
    out.dedup_by(|a, b| a.start == b.start && a.end == b.end && a.code == b.code);
    out
}

fn collect_sq_files(path: &Path, out: &mut Vec<PathBuf>) {
    if path.is_file() {
        if path.extension().and_then(|e| e.to_str()) == Some("sq") {
            out.push(path.to_path_buf());
        }
        return;
    }
    let Ok(entries) = fs::read_dir(path) else {
        return;
    };
    let mut paths: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
    paths.sort();
    for p in paths {
        if let Some(name) = p.file_name().and_then(|n| n.to_str())
            && (name.starts_with('.') || name == "target" || name == "node_modules" || name == "build")
        {
            continue;
        }
        collect_sq_files(&p, out);
    }
}

pub fn cmd_lint(args: &[String]) -> i32 {
    let mut json = false;
    let mut deny_warnings = false;
    let mut simplify = false;
    let mut targets = Vec::new();

    for arg in args {
        match arg.as_str() {
            "-h" | "--help" => {
                println!(
                    "Usage: squid lint [--simplify] [--json] [--deny-warnings] <FILE.sq|DIR...>\n\n\
                     Check Squid source files for unused imports, unused bindings, dead code, and common lints.\n\
                     --simplify rewrites whole views and redundant literal or duplicate copies in place before linting."
                );
                return 0;
            }
            "--json" => json = true,
            "--deny-warnings" => deny_warnings = true,
            "--simplify" => simplify = true,
            a if a.starts_with('-') => {
                eprintln!("Unknown option for `squid lint`: {a}");
                return 2;
            }
            path => targets.push(PathBuf::from(path)),
        }
    }

    if targets.is_empty() {
        targets.push(PathBuf::from("."));
    }

    let mut files = Vec::new();
    for t in &targets {
        if !t.exists() {
            eprintln!("Path not found: {}", t.display());
            return 2;
        }
        collect_sq_files(t, &mut files);
    }

    let mut total_warnings = 0usize;
    let mut total_hints = 0usize;
    let mut json_entries = Vec::new();

    for file in &files {
        let Ok(source) = fs::read_to_string(file) else {
            eprintln!("Failed to read {}", file.display());
            return 1;
        };
        let source = if simplify {
            let updated = simplify_source(&source);
            if updated != source {
                if let Err(error) = fs::write(file, &updated) {
                    eprintln!("Failed to update {}: {error}", file.display());
                    return 1;
                }
            }
            updated
        } else {
            source
        };
        let diags = lint_source_with_path(&source, Some(file));
        for d in &diags {
            let sev_str = match d.severity {
                LintSeverity::Warning => {
                    total_warnings += 1;
                    "warning"
                }
                LintSeverity::Hint => {
                    total_hints += 1;
                    "hint"
                }
            };
            let (line, col, _, _) = byte_to_line_col(&source, d.start);
            if json {
                json_entries.push(format!(
                    "{{\"file\":{},\"line\":{line},\"col\":{col},\"start\":{},\"end\":{},\"severity\":{sev_str:?},\"code\":{},\"message\":{}}}",
                    json_escape(&file.to_string_lossy()),
                    d.start,
                    d.end,
                    json_escape(d.code),
                    json_escape(&d.message),
                ));
            } else {
                println!(
                    "{}:{line}:{col}: {sev_str} [{}] {}",
                    file.display(),
                    d.code,
                    d.message
                );
            }
        }
    }

    if json {
        println!("[{}]", json_entries.join(","));
    } else if total_warnings == 0 && total_hints == 0 {
        println!("lint: {} file(s) clean", files.len());
    } else {
        println!(
            "lint: {total_warnings} warning(s), {total_hints} hint(s) across {} file(s)",
            files.len()
        );
    }

    if deny_warnings && total_warnings > 0 {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prelude_comparisons_require_unambiguous_names_and_exact_order() {
        let fixes = |src: &str| lint_source(src).into_iter()
            .filter(|d| d.code == "PREFER_PRELUDE")
            .filter_map(|d| d.fix.map(|f| f.edits[0].new_text.clone()))
            .collect::<Vec<_>>();
        let exact = "func smaller a -> b => if a < b then a else b";
        assert_eq!(fixes(exact), ["min a b"]);
        assert_eq!(fixes(&exact.replace('<', ">")), ["max a b"]);
        for source in [
            format!("func min a -> b => a + b\n{exact}"),
            format!("import {{ min }} from \"./math\"\n{exact}"),
            exact.replace("smaller ", "smaller min -> "),
            exact.replace('<', "<="),
            exact.replace("a else b", "b else a"),
            exact.replace("else b", "else b + 1"),
        ] {
            assert!(fixes(&source).is_empty(), "{source}");
        }
    }

    #[test]
    fn unfinished_todo_warns_on_the_intrinsic_token() {
        let source = "func example (): U32 => @todo // @todo\nconst note = \"@todo\"\n";
        let diagnostics = lint_source(source);
        let mut todos = diagnostics.iter().filter(|d| d.code == "UNFINISHED_TODO");
        let todo = todos.next().unwrap();
        assert_eq!(todo.severity, LintSeverity::Warning);
        assert_eq!(todo.start, source.find("@todo").unwrap());
        assert_eq!(&source[todo.start..todo.end], "@todo");
        assert!(todos.next().is_none());
    }

    #[test]
    fn detects_unused_and_duplicate_imports() {
        let src = "\
import * as text from \"std/text\"
import * as bytes from \"std/bytes\"
import { Eq, Format } from \"std/text\"

func main (s: Text): U32 =>
  return text.length s
";
        let diags = lint_source(src);
        let codes: Vec<(&str, &str)> = diags
            .iter()
            .map(|d| (d.code, d.message.as_str()))
            .collect();
        assert!(codes.iter().any(|(c, m)| *c == "UNUSED_IMPORT" && m.contains("bytes")));
        assert!(codes.iter().any(|(c, m)| *c == "UNUSED_IMPORT" && m.contains("std/text")));
        assert!(!codes.iter().any(|(c, m)| *c == "UNUSED_IMPORT" && m.contains("`text`")));
    }

    #[test]
    fn detects_unused_locals_and_params() {
        let src = "\
func live_helper (x: U32): U32 => x + 1

func demo (used: U32) -> (unused_param: U32) -> (_ignored: U32): U32 =>
  let unused_local = 42
  let _ok = 99
  let a = live_helper used
  let a = a + 1
  return a
";
        let diags = lint_source(src);
        assert!(diags.iter().any(|d| d.code == "UNUSED_PARAMETER" && d.message.contains("unused_param")));
        assert!(!diags.iter().any(|d| d.code == "UNUSED_PARAMETER" && d.message.contains("_ignored")));
        assert!(diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("unused_local")));
        assert!(!diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("_ok")));
        assert!(!diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`a`")));
    }

    #[test]
    fn detects_unreachable_code_and_match_arms() {
        let src = "\
func dead_after_if (x: U32): U32 =>
  if x > 0:
    return 1
  else:
    return 2
  return 3

func dead_arm (x: Maybe U32): U32 =>
  case x of
    _ => 0
    $Just n => n
";
        let diags = lint_source(src);
        assert!(diags.iter().any(|d| d.code == "UNREACHABLE_CODE"));
        assert!(diags.iter().any(|d| d.code == "UNREACHABLE_MATCH_ARM"));
    }

    #[test]
    fn detects_expression_lints() {
        let src = "\
func exprs (flag: Bool) -> (x: U32): Bool =>
  if true:
    let a = flag == true
    let b = not (not a)
    let c = if b then true else false
    let d = x == x
    return c and d
  return false
";
        let diags = lint_source(src);
        assert!(diags.iter().any(|d| d.code == "CONSTANT_CONDITION"));
        assert_eq!(diags.iter().filter(|d| d.code == "REDUNDANT_BOOL").count(), 3);
        assert!(diags.iter().any(|d| d.code == "SELF_COMPARISON"));
    }

    #[test]
    fn shorthand_record_literal_counts_as_read() {
        let src = "\
type Pair is data = $Pair { a: U32, b: U32 }
func mk (a: U32) -> (b: U32): Pair =>
  return $Pair { a, b }
";
        let diags = lint_source(src);
        assert!(diags.is_empty(), "unexpected diagnostics: {diags:?}");
    }

    #[test]
    fn unused_imports_not_masked_by_field_names_or_empty_braces() {
        let src = "\
import {} from \"std/sort\"
import { lines, parse_u32 } from \"std/text\"

type Box is data = $Box { lines: U32 }
func mk (x: U32): Box =>
  let _ = parse_u32 \"1\"
  return $Box { lines: x }
";
        let diags = lint_source(src);
        assert!(
            diags.iter().any(|d| d.code == "UNUSED_IMPORT" && d.message.contains("Empty import")),
            "expected empty import warning, got: {diags:?}"
        );
        assert!(
            diags.iter().any(|d| d.code == "UNUSED_IMPORT" && d.message.contains("`lines`")),
            "expected unused import warning for `lines` even though field `lines:` exists, got: {diags:?}"
        );
        assert!(
            !diags.iter().any(|d| d.code == "UNUSED_IMPORT" && d.message.contains("`parse_u32`")),
            "parse_u32 is used, got: {diags:?}"
        );
    }

    #[test]
    fn collection_patterns_track_bindings_and_pinned_refs() {
        let src = "\
func demo (xs: #[U32]) -> (rows: #[#[2; U32]]): U32 =>
  let expected = 7
  let [first, ...rest] = xs else:
    return 0
  let total: U32 = first + rest.length
  for [x, _] in rows:
    total := self + x
  if let [^expected, unused_tail] = xs:
    return total
  return total
";
        let diags = lint_source(src);
        assert!(
            diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`unused_tail`")),
            "expected unused_tail warning, got: {diags:?}"
        );
        assert!(
            !diags.iter().any(|d| d.message.contains("`expected`")),
            "pinned ^expected should count as used and not a new local, got: {diags:?}"
        );
        assert!(
            !diags.iter().any(|d| d.message.contains("`first`") || d.message.contains("`rest`") || d.message.contains("`x`")),
            "used collection bindings should not warn, got: {diags:?}"
        );
    }

    #[test]
    fn detects_new_squid_lints_and_fixes() {
        let src = "\
func demo (xs: own #[U32]) -> (n: U32) -> (flag: Bool): U32 =>
  xs.push 1
  let y: U32 = n.copy
  y := self
  y := 1
  y := 2
  let _ = 5.copy
  let _ = y << 1 + 2
  let out: #[U32] = #[]
  for i in 0..n:
    out := self.push i
  let _ = #[xs[i] * 2 | i <- 0..xs.length]
  if flag:
    if xs.length == 0:
      return @hole
  if xs.length > 0:
    return y
  else:
    return out.length

func dup_case (m: Maybe U32): U32 =>
  case m of
    $Nothing => return 0
    $Nothing => return 1
    $Just v => return v
";
        let diags = lint_source(src);
        let has = |code: &str| diags.iter().any(|d| d.code == code);
        assert!(has("DISCARDED_RESULT"), "missing DISCARDED_RESULT: {diags:?}");
        assert!(has("REDUNDANT_SELF_REBIND"), "missing REDUNDANT_SELF_REBIND: {diags:?}");
        assert!(has("DEAD_ASSIGNMENT"), "missing DEAD_ASSIGNMENT: {diags:?}");
        assert!(has("UNNECESSARY_COPY"), "missing UNNECESSARY_COPY: {diags:?}");
        assert!(has("BITWISE_PRECEDENCE"), "missing BITWISE_PRECEDENCE: {diags:?}");
        assert!(has("LOOP_PUSH_WITHOUT_CAPACITY"), "missing LOOP_PUSH_WITHOUT_CAPACITY: {diags:?}");
        assert!(has("MISSING_SPARK"), "missing MISSING_SPARK: {diags:?}");
        assert!(has("COLLAPSIBLE_IF"), "missing COLLAPSIBLE_IF: {diags:?}");
        assert!(has("INEFFICIENT_LENGTH_CHECK"), "missing INEFFICIENT_LENGTH_CHECK: {diags:?}");
        assert!(has("TODO_HOLE"), "missing TODO_HOLE: {diags:?}");
        assert!(has("UNNECESSARY_ELSE_AFTER_RETURN"), "missing UNNECESSARY_ELSE_AFTER_RETURN: {diags:?}");
        assert!(has("DUPLICATE_MATCH_ARM"), "missing DUPLICATE_MATCH_ARM: {diags:?}");

        let disc = diags.iter().find(|d| d.code == "DISCARDED_RESULT").unwrap();
        assert_eq!(disc.fix.as_ref().unwrap().edits[0].new_text, "xs := self.push 1");
    }

    #[test]
    fn capacity_fix_stays_at_the_outer_loop_and_requires_a_simple_bound() {
        let src = "\
func collect (grid: #[#[U32]]): #[U32] =>
  let out = #[] // accumulator
  for y in 0..grid.length:
    let row = grid[y]
    for x in 0..row.length:
      out := self.push row[x]
  return out
";
        let capacity_hint = |source: &str| {
            lint_source(source)
                .into_iter()
                .find(|d| d.code == "LOOP_PUSH_WITHOUT_CAPACITY")
                .unwrap()
                .fix
        };
        let fix = capacity_hint(src).unwrap();
        let edit = &fix.edits[0];
        assert_eq!(&src[edit.start..edit.end], "#[]");
        assert_eq!(edit.new_text, "Array.with_capacity grid.length");

        let delayed = src.replace("  for y in 0..grid.length:", "  let count = grid.length\n  for y in 0..count:");
        let fix = capacity_hint(&delayed).unwrap();
        let edit = &fix.edits[0];
        assert_eq!(edit.start, delayed.find("for y").unwrap());
        assert_eq!(edit.start, edit.end);
        assert_eq!(edit.new_text, "out := self.reserve count\n  ");

        let computed = src.replace("0..grid.length", "0..(grid.length + 1)");
        assert!(capacity_hint(&computed).is_none());
        let shadowed = src.replace("for x in 0..row.length:", "for x in 0..row.length:\n      let out: #[U32] = #[1]");
        assert!(capacity_hint(&shadowed).is_none());
    }

    #[test]
    fn whole_array_slice_fix_preserves_snapshot_loops() {
        let src = "\
func sum (xs: own #[U32]): U32 =>
  let total = 0
  for x in (Array.slice xs 0 xs.length):
    total := self + x
  return total
";
        let slice_hint = |source: &str| {
            lint_source(source)
                .into_iter()
                .find(|d| d.code == "NEEDLESS_COLLECT_OR_COPY_IN_LOOP")
                .unwrap()
                .fix
        };
        let fix = slice_hint(src).unwrap();
        let edit = &fix.edits[0];
        assert_eq!(&src[edit.start..edit.end], "(Array.slice xs 0 xs.length)");
        assert_eq!(edit.new_text, "xs");

        let mutating = src.replace("    total :=", "    xs := self.push x\n    total :=");
        assert!(slice_hint(&mutating).is_none());
        let partial = src.replace("0 xs.length", "0 1");
        assert!(slice_hint(&partial).is_none());
    }

    #[test]
    fn detects_optimization_lints_and_fixes() {
        let src = "\
import * as map from \"std/map\"
import * as regex from \"std/regex\"

func optimize_me (xs: own #[U32]) -> (raw: Text) -> (opt: Maybe #[U32]) -> (tbl: map.Map [U32, U32]) -> (k: U32) -> (flag: Bool): U32 =>
  let acc: #[U32] = Array.with_capacity 8
  for i in 0..xs.length:
    let pat = regex.compile \"[0-9]+\"
    let snap = raw.copy
    acc := Array.concat self #[i]
    acc := self.extend #[i]
    xs := @array.set self i 1
    let _ = (pat, snap)
  let fallback = Maybe.unwrap_or (Array.create 10 0u32) opt
  for x in xs.copy:
    let _ = x
  for y in (collect xs):
    let _ = y
  if map.contains k tbl:
    let _ = map.get k tbl
  let z: U32 = k + 0
  let w = z.to_u32
  let b = not (not flag)
  let _ = (fallback, w, b)
  return acc.length
";
        let diags = lint_source(src);
        let has = |code: &str| diags.iter().any(|d| d.code == code);
        assert!(has("SUBOPTIMAL_BOXED_INT_MAP"), "missing SUBOPTIMAL_BOXED_INT_MAP: {diags:?}");
        assert!(has("LOOP_INVARIANT_WORK"), "missing LOOP_INVARIANT_WORK: {diags:?}");
        assert!(has("LOOP_COPY_OVERHEAD"), "missing LOOP_COPY_OVERHEAD: {diags:?}");
        assert!(has("QUADRATIC_CONCAT_IN_LOOP"), "missing QUADRATIC_CONCAT_IN_LOOP: {diags:?}");
        assert!(has("LOOP_EXTEND_SINGLE_LITERAL"), "missing LOOP_EXTEND_SINGLE_LITERAL: {diags:?}");
        assert!(has("ARRAY_SET_IN_LOOP"), "missing ARRAY_SET_IN_LOOP: {diags:?}");
        assert!(has("EAGER_UNWRAP_OR_FALLBACK"), "missing EAGER_UNWRAP_OR_FALLBACK: {diags:?}");
        assert!(has("NEEDLESS_COLLECT_OR_COPY_IN_LOOP"), "missing NEEDLESS_COLLECT_OR_COPY_IN_LOOP: {diags:?}");
        assert!(has("DOUBLE_MAP_LOOKUP"), "missing DOUBLE_MAP_LOOKUP: {diags:?}");
        assert!(has("ALGEBRAIC_SIMPLIFICATION"), "missing ALGEBRAIC_SIMPLIFICATION: {diags:?}");
        assert!(has("REDUNDANT_IDENTITY_CAST"), "missing REDUNDANT_IDENTITY_CAST: {diags:?}");

        let concat_diag = diags.iter().find(|d| d.code == "QUADRATIC_CONCAT_IN_LOOP").unwrap();
        assert_eq!(concat_diag.fix.as_ref().unwrap().edits[0].new_text, "self.push i");

        let extend_diag = diags.iter().find(|d| d.code == "LOOP_EXTEND_SINGLE_LITERAL").unwrap();
        assert_eq!(extend_diag.fix.as_ref().unwrap().edits[0].new_text, "self.push i");

        let set_diag = diags.iter().find(|d| d.code == "ARRAY_SET_IN_LOOP").unwrap();
        assert_eq!(set_diag.fix.as_ref().unwrap().edits[0].new_text, "xs[i] := 1");

        let unwrap_diag = diags.iter().find(|d| d.code == "EAGER_UNWRAP_OR_FALLBACK").unwrap();
        assert_eq!(
            unwrap_diag.fix.as_ref().unwrap().edits[0].new_text,
            "unwrap_or_else (func () => Array.create 10 0u32)"
        );

        let hoist_diag = diags.iter().find(|d| d.code == "LOOP_INVARIANT_WORK").unwrap();
        assert!(hoist_diag.fix.as_ref().unwrap().title.contains("Hoist invariant"));

        let cast_diag = diags.iter().find(|d| d.code == "REDUNDANT_IDENTITY_CAST").unwrap();
        assert_eq!(cast_diag.fix.as_ref().unwrap().edits[0].new_text, "");
    }

    #[test]
    fn detects_prefer_prelude_lints_and_fixes() {
        let src = "\
import { collect } from \"std/iter\"

func idiomatic (a: U32) -> (b: U32) -> (x: I32) -> (f: F32) -> (xs: #[U32]) -> (opt: Maybe U32) -> (res: Result [U32, Text]): U32 =>
  let m1 = if a < b then a else b
  let m2 = if a < b then b else a
  let a1 = if x < 0i32 then -x else x
  let c1 = min b (max a m1)
  let id_fn = func v => v
  let k_fn = func _ => 42
  let big: U64 = U64.from a
  let s1 = F32.sqrt f
  let n1 = Bool.not true
  let l1 = @array.length xs
  let g1 = @array.get xs 0
  let filled = @array.fill 4 0u32
  let copy_xs: #[U32] = #[]
  for item in xs:
    copy_xs := self.push item
  let u1 = case opt of
    $Just v => v
    $Nothing => 0
  let is1 = case opt of
    $Just _ => true
    $Nothing => false
  let mapped = case opt of
    $Just v => $Just (id_fn v)
    $Nothing => $Nothing
  let mb = case res of
    $Ok v => $Just v
    $Err _ => $Nothing
  let _ = (m2, a1, c1, k_fn, big, s1, n1, l1, g1, filled, copy_xs, u1, is1, mapped, mb)
  return collect xs |> Array.length
";
        let diags = lint_source(src);
        let prelude_and_intr_fixes: Vec<String> = diags
            .iter()
            .filter(|d| matches!(d.code, "PREFER_PRELUDE" | "RAW_INTRINSIC"))
            .filter_map(|d| d.fix.as_ref().map(|f| f.edits[0].new_text.clone()))
            .collect();

        for expected in [
            "", // remove `import { collect } from "std/iter"`
            "abs x",
            "clamp a b m1",
            "identity",
            "always 42",
            "from",
            "sqrt",
            "not",
            "xs.length",
            "xs.at 0",
            "Array.create",
            "let copy_xs: #[U32] = collect xs",
            "Maybe.unwrap_or 0 opt",
            "Maybe.is_some opt",
            "Maybe.map id_fn opt",
            "Result.to_maybe res",
        ] {
            assert!(
                prelude_and_intr_fixes.iter().any(|f| f == expected),
                "missing PREFER_PRELUDE/RAW_INTRINSIC fix `{expected}` in {prelude_and_intr_fixes:?}"
            );
        }

        let updates = lint_source_with_path(
            "func add (own v) =>\n  let xs: #[U32] = #[]\n  xs := @storage.push self 1\n  v.items := @storage.push self 1\n  return (v, xs)\n",
            Some(Path::new("src/main.sq")),
        );
        let storage: Vec<_> = updates
            .iter()
            .filter(|d| d.code == "RAW_INTRINSIC")
            .collect();
        assert_eq!(storage.len(), 2);
        assert_eq!(
            storage[0].fix.as_ref().unwrap().edits[0].new_text,
            "self.push"
        );
        assert_eq!(storage[1].severity, LintSeverity::Hint);
        assert!(storage[1].fix.is_none());

        // Warn only when a known equivalent is available. Library files are exempt.
        let intr_src = "\
func low_level (a: U32) -> (b: U32) -> (f: F32): U64 =>
  let s = @u32.add a b
  let r = @f32.sqrt f
  let w = @u32.to_u64 s
  let cap: #[U32] = @storage.with_capacity 8
  let _ = @simd.u8x16.splat 1u8
  let _ = @u64.mul_wide w w
  let _ = @array.set cap 0 1
  cap := do:
    let _ = @storage.pop self
    break self
  let fixed: #[1; U32] = #[1]
  let _ = @storage.concat fixed fixed
  if w == 0u64:
    @panic \"boom\"
  let squared = @spark #[i * i | i <- 0..8]
  let parallel = @par_spark #[i * i | i <- 0..8]
  let total = @par_reduce 0 (func a -> b => a + b) #[i | i <- 0..8]
  let copied = @copy squared
  let _ = (r, cap, parallel, total, copied)
  return w
";
        let app_diags = lint_source_with_path(intr_src, Some(Path::new("src/main.sq")));
        let raw_msgs: Vec<&str> = app_diags
            .iter()
            .filter(|d| d.code == "RAW_INTRINSIC")
            .map(|d| d.message.as_str())
            .collect();
        assert_eq!(raw_msgs.len(), 4, "expected warnings only for the four known equivalents, got: {raw_msgs:?}");
        assert!(app_diags.iter().any(|d| d.code == "RAW_INTRINSIC"
            && d.fix.as_ref().is_some_and(|f| f.edits[0].new_text == "a + b")));
        assert!(app_diags.iter().any(|d| d.code == "RAW_INTRINSIC"
            && d.fix.as_ref().is_some_and(|f| f.edits[0].new_text == "sqrt")));
        assert!(app_diags.iter().any(|d| d.code == "RAW_INTRINSIC"
            && d.fix.as_ref().is_some_and(|f| f.edits[0].new_text == "s.to_u64")));

        let lib_diags = lint_source_with_path(intr_src, Some(Path::new("std/custom.sq")));
        assert!(
            !lib_diags.iter().any(|d| d.code == "RAW_INTRINSIC"),
            "std/ library code should not emit RAW_INTRINSIC: {lib_diags:?}"
        );
    }

    #[test]
    fn length_check_hint_skips_views_vectors_and_structs_without_is_empty() {
        let src = "\
import * as text from \"std/text\"

type Span is data = $Span { length: U32 }
type WithEmpty is data = $WithEmpty { length: U32 }
func WithEmpty.is_empty (w: WithEmpty): Bool => w.length == 0

func check_all (input: Text) -> (view: &[U32]) -> (v: Vec2) -> (sp: Span) -> (we: WithEmpty) -> (xs: #[U32]): Bool =>
  let ls = text.lines input
  for line in ls:
    if line.length == 0: continue
  let sub = &xs[0..xs.length]
  let local_span = $Span { length: 0 }
  return view.length == 0 or sub.length == 0 or v.length == 0 or sp.length == 0 or local_span.length == 0 or we.length == 0 or xs.length == 0
";
        let diags = lint_source(src);
        let msgs: Vec<&str> = diags
            .iter()
            .filter(|d| d.code == "INEFFICIENT_LENGTH_CHECK")
            .map(|d| d.message.as_str())
            .collect();
        assert!(
            msgs.iter().any(|m| m.contains("xs.is_empty")),
            "expected xs.is_empty hint, got: {msgs:?}"
        );
        assert!(
            msgs.iter().any(|m| m.contains("we.is_empty")),
            "expected we.is_empty hint, got: {msgs:?}"
        );
        for forbidden in [
            "line.is_empty",
            "view.is_empty",
            "sub.is_empty",
            "v.is_empty",
            "sp.is_empty",
            "local_span.is_empty",
        ] {
            assert!(
                !msgs.iter().any(|m| m.contains(forbidden)),
                "unexpected {forbidden} hint in: {msgs:?}"
            );
        }
    }

    #[test]
    fn false_positive_regressions_from_ink_audit() {
        // 1. Multi-line `let (a, b) = case ... of` must not shadow parameter `arena` on its own RHS.
        let shadow_src = "\
func step (decisions: Maybe U32) -> (arena: own #[U32]): #[U32] =>
  let (events, arena) = case decisions of
    $Nothing => (0u32, arena)
    $Just n => (n, arena)
  let _ = events
  return arena
";
        let shadow_diags = lint_source(shadow_src);
        assert!(
            !shadow_diags.iter().any(|d| d.code == "UNUSED_PARAMETER"),
            "multi-line let RHS should read outer param before binding: {shadow_diags:?}"
        );

        // 2. Single-binding unused import names the binding.
        let imp_src = "import { Vec4 } from \"std/vector\"\nfunc ok (): U32 => 1\n";
        let imp_diags = lint_source(imp_src);
        assert!(
            imp_diags
                .iter()
                .any(|d| d.code == "UNUSED_IMPORT" && d.message.contains("`Vec4`")),
            "single-binding UNUSED_IMPORT should name `Vec4`: {imp_diags:?}"
        );

        // 3. Float NaN guard `x == x` is not flagged by SELF_COMPARISON.
        let nan_src = "\
func not_nan (a: F32) => func (b: F64) -> (arr: #[F32]): Bool =>
  let xs = Array.create 4 0.0
  let lx = xs[0]
  let ly = arr[0]
  return a == a and b == b and lx == lx and ly == ly
";
        let nan_diags = lint_source(nan_src);
        assert!(
            !nan_diags.iter().any(|d| d.code == "SELF_COMPARISON"),
            "float `x == x` NaN guards must not emit SELF_COMPARISON: {nan_diags:?}"
        );

        // 4. Positive-evidence INEFFICIENT_LENGTH_CHECK skips unannotated params and destructured views.
        let len_src = "\
func poly keys -> pair =>
  let (states, _) = pair
  return keys.length == 0 or states.length == 0
";
        let len_diags = lint_source(len_src);
        assert!(
            !len_diags.iter().any(|d| d.code == "INEFFICIENT_LENGTH_CHECK"),
            "unknown/polymorphic types must not emit INEFFICIENT_LENGTH_CHECK: {len_diags:?}"
        );

        // 5. SUBOPTIMAL_BOXED_INT_MAP only triggers on std/map `Map`, not custom `../lib/map`.
        // 6. LOOP_COPY_OVERHEAD ignores module-qualified `linear.copy` calls.
        let mod_src = "\
import * as custom_map from \"../lib/map\"
import * as linear from \"../lib/linear\"

func use_custom (tbl: custom_map.Map [U32, U32]) -> (xs: own #[U32]) -> (ref_xs: #[U32]): #[U32] =>
  let _ = tbl
  for i in 0..4:
    let _ = i
    xs := linear.copy self ref_xs
  return xs
";
        let mod_diags = lint_source(mod_src);
        assert!(
            !mod_diags.iter().any(|d| d.code == "SUBOPTIMAL_BOXED_INT_MAP"),
            "non-std/map Map must not emit SUBOPTIMAL_BOXED_INT_MAP: {mod_diags:?}"
        );
        assert!(
            !mod_diags.iter().any(|d| d.code == "LOOP_COPY_OVERHEAD"),
            "module-qualified linear.copy must not emit LOOP_COPY_OVERHEAD: {mod_diags:?}"
        );

        // 6b. LOOP_COPY_OVERHEAD ignores lambda params, case/if-let binders, and field accesses inside loops.
        let loop_binders_src = "\
import * as map from \"std/map\"

func update_all (keys: #[String]) -> (items: #[{ vals: #[U32] }]): map.Map [String, #[U32]] =>
  let tbl = map.with_capacity keys.length
  for k in keys:
    tbl := self.upsert k #[1u32] (func xs => xs.copy.push 1u32)
    if let $Just cur = tbl.get k:
      let _ = cur.copy
    let _ = case tbl.get k of
      $Just found => found.copy
      $Nothing => #[]
  for item in items:
    let _ = item.vals.copy
  return tbl
";
        let loop_binders_diags = lint_source(loop_binders_src);
        assert!(
            !loop_binders_diags.iter().any(|d| d.code == "LOOP_COPY_OVERHEAD"),
            "lambda/case/if-let binders and field copies must not emit LOOP_COPY_OVERHEAD: {loop_binders_diags:?}"
        );

        // 7. PREFER_PRELUDE: parenthesize negative unwrap_or default, use Maybe.is_none, sound clamp only.
        let prelude_src = "\
func helpers (opt: Maybe F32) -> (raw: F32) -> (limit: F32) -> (t0: F32) -> (t1: F32): F32 =>
  let a = case opt of
    $Just v => v
    $Nothing => -1.0
  let missing = case opt of
    $Just _ => false
    $Nothing => true
  let near = 0.0
  let far = 1.0
  near := max self (min t0 t1)
  far := min self (max t0 t1)
  let bounded = max 0.0 (min raw limit)
  let unit = max 0.0 (min raw 1.0)
  return if missing then a + near + far else bounded + unit
";
        let prelude_diags = lint_source(prelude_src);
        let fixes: Vec<String> = prelude_diags
            .iter()
            .filter(|d| d.code == "PREFER_PRELUDE")
            .filter_map(|d| d.fix.as_ref().map(|f| f.edits[0].new_text.clone()))
            .collect();
        assert!(
            fixes.iter().any(|f| f == "Maybe.unwrap_or (-1.0) opt"),
            "negative fallback must be parenthesized: {fixes:?}"
        );
        assert!(
            fixes.iter().any(|f| f == "Maybe.is_none opt"),
            "expected Maybe.is_none suggestion: {fixes:?}"
        );
        assert!(
            !fixes.iter().any(|f| f.starts_with("clamp ")),
            "reordered floating-point comparisons can change the result: {fixes:?}"
        );
        assert!(
            !fixes.iter().any(|f| f.contains("self") || f.contains("limit")),
            "unsound clamp on self or unknown max/min upper bound must not trigger: {fixes:?}"
        );

        // 8. RAW_INTRINSIC `@storage.extend self` suggests `self.extend_view` for views,
        //    skips unannotated polymorphic params, and exempts `#run` / `.rodata` const slabs.
        let ext_src = "\
const zero_slab: #[U32] = #run (Array.create 16 0u32)
type Node is data = $Node { name: &[U32] }

func extend_cases (dst: own #[U32]) -> (arr: #[U32]) -> (view: &[U32]) -> (parts: #[&[U32]]) -> (node: Node) -> poly: #[U32] =>
  dst := @storage.extend self arr
  dst := @storage.extend self view
  dst := @storage.extend self (&arr[0..arr.length])
  dst := @storage.extend self parts[0]
  dst := @storage.extend self node.name
  dst := @storage.extend self poly
  dst := @storage.extend self zero_slab
  return dst
";
        let ext_diags = lint_source_with_path(ext_src, Some(Path::new("src/app.sq")));
        let ext_fixes: Vec<String> = ext_diags
            .iter()
            .filter(|d| d.code == "RAW_INTRINSIC")
            .filter_map(|d| d.fix.as_ref().map(|f| f.edits[0].new_text.clone()))
            .collect();
        assert_eq!(
            ext_fixes.iter().filter(|f| f.as_str() == "self.extend").count(),
            1,
            "expected 1 self.extend fix (for arr), got: {ext_fixes:?}"
        );
        assert_eq!(
            ext_fixes.iter().filter(|f| f.as_str() == "self.extend_view").count(),
            4,
            "expected 4 self.extend_view fixes (view, slice, parts[0], node.name), got: {ext_fixes:?}"
        );
        assert_eq!(
            ext_diags.iter().filter(|d| d.code == "RAW_INTRINSIC").count(),
            5,
            "unannotated polymorphic `poly` should not emit RAW_INTRINSIC: {ext_diags:?}"
        );

        // 9. `use expr #[x | x <- xs]` must not treat `<-` inside comprehension brackets as `use pat <- rhs`.
        let use_comp_src = "\
func check_comp (check_eq: #[U32] -> #[U32] -> ()) -> (left: #[U32]): () =>
  use check_eq #[1, 2] #[x | x <- left]
  return ()
";
        let use_comp_diags = lint_source(use_comp_src);
        assert!(
            !use_comp_diags
                .iter()
                .any(|d| matches!(d.code, "UNUSED_LOCAL" | "UNUSED_PARAMETER")),
            "comprehension `<-` inside `use expr` must not bind LHS tokens as locals: {use_comp_diags:?}"
        );

        // 10. DISCARDED_RESULT skips module-qualified calls and single-expression bodies,
        //     and DEAD_ASSIGNMENT scans multi-line RHS continuations for `self`.
        let stmt_src = "\
import * as array from \"std/array\"

func concat_body (a: #[U32]) -> (b: #[U32]): #[U32] =>
  array.concat a b

func multi_line_rebind (x: U32) -> (y: U32): #[U32] =>
  let out: #[U32] = #[]
  out := array.concat #[x] self
  out := array.concat #[
    x,
    y,
  ] self
  return out
";
        let stmt_diags = lint_source(stmt_src);
        assert!(
            !stmt_diags
                .iter()
                .any(|d| matches!(d.code, "DISCARDED_RESULT" | "DEAD_ASSIGNMENT")),
            "module-qualified single-expr body and multi-line self RHS must not false-positive: {stmt_diags:?}"
        );
    }

    #[test]
    fn labeled_loops_else_cond_and_inline_if_let_produce_no_false_positives() {
        let src = "\
func demo (xs: &[U8]) -> (n: U32) -> (opt: Maybe U32) -> (pairs: #[(U32, U32)]): U32 =>
  let mut_i: 0..4096 = 0
  let res = do:
    for[outer] i in 0..<n:
      while[scan] mut_i < n:
        if xs[mut_i] == 0: continue[scan]
        else if xs[mut_i] == 1: break[outer]
        else let $Just v = opt: return[do] v
        else: return[demo] i
    for[unused_label] k in 0..n:
      mut_i := self + k
    for[inf] ever:
      break[inf]
    while[drain] let $Just item = opt:
      if item == 0: break[drain]
      mut_i := self + item
    for [a, b] in pairs:
      mut_i := a + b
    if n == 1:
      return[do] 1
    else if n == 2:
      return[do] 2
    return[do] mut_i
  return res
";
        let diags = lint_source(src);
        assert!(
            diags.is_empty(),
            "expected zero false-positive lint diagnostics, got: {diags:?}"
        );

        // An unconditional `else:` whose branches all exit must still flag unreachable code after it.
        let unreachable_src = "\
func dead (n: U32): U32 =>
  if n == 1: return 1
  else if n == 2: return 2
  else: return 3
  return 4
";
        let dead_diags = lint_source(unreachable_src);
        assert!(
            dead_diags.iter().any(|d| d.code == "UNREACHABLE_CODE"),
            "expected UNREACHABLE_CODE after exhaustive single-line if/else if/else chain: {dead_diags:?}"
        );

        // Loop label matching an unused local variable name must not suppress UNUSED_LOCAL.
        let shadowed_lbl = "\
func shadow (n: U32): U32 =>
  let outer = 99
  for[outer] i in 0..n:
    if i == 1: break[outer]
  return 0
";
        let shadow_diags = lint_source(shadowed_lbl);
        assert!(
            shadow_diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`outer`")),
            "loop label `outer` should not mark local variable `outer` as used: {shadow_diags:?}"
        );
    }

    #[test]
    fn loop_element_rebind_catches_dead_loop_var_updates_without_false_positives() {
        let bad = "\
type Box = { x: U32 }

func bad_cases (ts: #[U32]) -> (boxes: #[Box]): U32 =>
  let count = 0u32
  for t in ts:
    t := 12
  for t in ts: t := 12
  for b in boxes:
    b.x := 12
  for b in boxes:
    b.x := b.x + 1
  for i in 0..5:
    i := 99
    count := self + 1
  return count
";
        let diags = lint_source(bad);
        let rebinds: Vec<_> = diags
            .iter()
            .filter(|d| d.code == "LOOP_ELEMENT_REBIND")
            .collect();
        assert_eq!(rebinds.len(), 5, "expected 5 LOOP_ELEMENT_REBIND warnings, got: {diags:?}");
        assert!(
            rebinds[0].message.contains("does not update the iterated collection"),
            "collection message mismatch: {}",
            rebinds[0].message
        );
        assert!(
            rebinds[4].message.contains("does not affect iteration"),
            "range message mismatch: {}",
            rebinds[4].message
        );
        // Should not also emit misleading `UNUSED_LOCAL` on `t` / `i` that triggered LOOP_ELEMENT_REBIND.
        assert!(
            !diags.iter().any(|d| d.code == "UNUSED_LOCAL"),
            "LOOP_ELEMENT_REBIND should suppress duplicate UNUSED_LOCAL: {diags:?}"
        );

        // Valid patterns that MUST NOT trigger LOOP_ELEMENT_REBIND:
        let good = "\
type Box = { x: U32 }

func good_cases (ts: #[U32]) -> (boxes: #[Box]): U32 =>
  let total = 0u32
  for t in ts:
    if t > 10:
      t := 10
    total := self + t
  for b in boxes:
    b.x := self + 1
    total := self + b.x
  for x in ts:
    while x > 1:
      total := self + 1
      x := self >> 1
  for x in ts:
    for ever:
      if x == 0: break
      x := self - 1
  for t in ts:
    total := self + t
    let t = 0u32
    t := 12
    total := self + t
  return total
";
        let good_diags = lint_source(good);
        assert!(
            !good_diags.iter().any(|d| d.code == "LOOP_ELEMENT_REBIND"),
            "unexpected LOOP_ELEMENT_REBIND on live rebindings: {good_diags:?}"
        );
    }

    #[test]
    fn in_place_update_for_loops_suppress_dead_rebind_and_warn_when_noop() {
        let good = "\
type Tok = { start: U32, len: U32 }
type Instr is data = | $Nop | $Call U32

func update_cases (own ts: #[U32]) -> (own toks: #[Tok]) -> (own pairs: #[(U32, U32)]) -> (own code: %[Instr]) -> (own grid: #[#[U32]]): U32 =>
  for x := in ts: x := self + 1
  for t := in toks:
    t.start := self + 5
  for (_, v) := in pairs:
    v := 0
  for[outer] $Call fn_id := in code:
    if fn_id == 0: continue[outer]
    fn_id := self + 10
  for row := in grid:
    for x := in row:
      x := self * 2
  return ts.length + toks.length + pairs.length + code.length + grid.length
";
        let good_diags = lint_source(good);
        assert!(
            !good_diags.iter().any(|d| matches!(
                d.code,
                "LOOP_ELEMENT_REBIND" | "UNUSED_LOCAL" | "UNUSED_IN_PLACE_UPDATE"
            )),
            "unexpected lint on valid in-place update loops: {good_diags:?}"
        );

        let noop = "\
func noop_cases (own ts: #[U32]): U32 =>
  let total = 0u32
  for x := in ts:
    total := self + x
  for x := in ts: total := self + x
  return total
";
        let noop_diags = lint_source(noop);
        let unused_upd: Vec<_> = noop_diags
            .iter()
            .filter(|d| d.code == "UNUSED_IN_PLACE_UPDATE")
            .collect();
        assert_eq!(
            unused_upd.len(),
            2,
            "expected 2 UNUSED_IN_PLACE_UPDATE warnings, got: {noop_diags:?}"
        );
    }

    #[test]
    fn tuple_rebind_lhs_does_not_mask_unused_local() {
        let src = "\
func demo (x: U32): U32 =>
  let a = 1u32
  let b = 2u32
  (a, b) := (x, 3u32)
  return a
";
        let diags = lint_source(src);
        assert!(
            diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`b`")),
            "expected UNUSED_LOCAL for `b` written only in tuple rebind LHS: {diags:?}"
        );
        assert!(
            !diags.iter().any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`a`")),
            "unexpected UNUSED_LOCAL for read local `a`: {diags:?}"
        );

        let swap = "\
func swap_demo (): U32 =>
  let a = 1u32
  let b = 2u32
  (a, b) := (b, a)
  return a + b
";
        let swap_diags = lint_source(swap);
        assert!(
            !swap_diags.iter().any(|d| d.code == "UNUSED_LOCAL"),
            "unexpected UNUSED_LOCAL on tuple swap: {swap_diags:?}"
        );
    }

    #[test]
    fn tuple_rebind_inline_let_tracks_bindings_and_self_reads() {
        let src = "\
func drain_demo (): U32 =>
  let q = 1u32
  (q, let popped) := (self + 1, self * 10)
  (q, let unused_x) := (self + 1, 99u32)
  return q + popped
";
        let diags = lint_source(src);
        assert!(
            diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`unused_x`")),
            "expected UNUSED_LOCAL for `unused_x` in tuple rebind let: {diags:?}"
        );
        assert!(
            !diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`popped`")),
            "unexpected UNUSED_LOCAL for `popped`: {diags:?}"
        );
        assert!(
            !diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`q`")),
            "unexpected UNUSED_LOCAL for `q`: {diags:?}"
        );

        let only_self = "\
func pop_once (): U32 =>
  let q = 5u32
  (q, let popped) := (self + 1, self * 2)
  return popped
";
        let only_self_diags = lint_source(only_self);
        assert!(
            !only_self_diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`q`")),
            "expected `self` on tuple rebind RHS to count as a read of `q`: {only_self_diags:?}"
        );
    }

    #[test]
    fn use_pattern_destructuring_tracks_bindings() {
        let src = "\
func demo (opt: Maybe (U32, U32)): Maybe U32 => do try:
  use (used_a, unused_b): (U32, U32) <- opt
  return $Just used_a
";
        let diags = lint_source(src);
        assert!(
            diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`unused_b`")),
            "expected UNUSED_LOCAL for `unused_b`: {diags:?}"
        );
        assert!(
            !diags
                .iter()
                .any(|d| d.code == "UNUSED_LOCAL" && d.message.contains("`used_a`")),
            "unexpected UNUSED_LOCAL for `used_a`: {diags:?}"
        );
    }
}
