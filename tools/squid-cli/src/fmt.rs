#![forbid(unsafe_code)]

use crate::{Toolchain, run_squidc};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq, Eq)]
struct Token {
    text: String,
    start: usize,
    end: usize,
    kind: TokKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum TokKind {
    Ident,
    Number,
    StringLit,
    CharLit,
    Comment,
    Symbol,
}

fn is_ident_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_'
}

fn is_ident_continue(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn lex_line(line: &str) -> Vec<Token> {
    let bytes = line.as_bytes();
    let n = bytes.len();
    let mut i = 0usize;
    let mut out = Vec::new();

    while i < n {
        let b = bytes[i];
        if b == b' ' || b == b'\t' || b == b'\r' {
            i += 1;
            continue;
        }
        // Line comment
        if b == b'/' && i + 1 < n && bytes[i + 1] == b'/' {
            out.push(Token {
                text: line[i..].trim_end().to_string(),
                start: i,
                end: n,
                kind: TokKind::Comment,
            });
            break;
        }
        // Byte string literal b"..."
        if b == b'b' && i + 1 < n && bytes[i + 1] == b'"' {
            let start = i;
            i += 2;
            while i < n {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Token {
                text: line[start..i].to_string(),
                start,
                end: i,
                kind: TokKind::StringLit,
            });
            continue;
        }
        // String literal "..."
        if b == b'"' {
            let start = i;
            i += 1;
            while i < n {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Token {
                text: line[start..i].to_string(),
                start,
                end: i,
                kind: TokKind::StringLit,
            });
            continue;
        }
        // Char literal '...'
        if b == b'\'' {
            let start = i;
            i += 1;
            while i < n {
                if bytes[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if bytes[i] == b'\'' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            out.push(Token {
                text: line[start..i].to_string(),
                start,
                end: i,
                kind: TokKind::CharLit,
            });
            continue;
        }
        // Number literal (hex/bin/decimal/float with optional type suffix)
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
            // Optional numeric suffix (u8, u32, u64, i32, i64, f32, f64)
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
            out.push(Token {
                text: line[start..i].to_string(),
                start,
                end: i,
                kind: TokKind::Number,
            });
            continue;
        }
        // Identifier / keyword
        if is_ident_start(b) {
            let start = i;
            i += 1;
            while i < n && is_ident_continue(bytes[i]) {
                i += 1;
            }
            out.push(Token {
                text: line[start..i].to_string(),
                start,
                end: i,
                kind: TokKind::Ident,
            });
            continue;
        }
        // Multi-char symbols (longest match first)
        let rem = &line[i..];
        let multi = [
            "...", "<<<", ">>>", ":=", "=>", "->", "<-", "|>", "<|", "==", "!=", "<=", ">=",
            "<<", ">>", "**", "..",
        ]
        .iter()
        .copied()
        .find(|op| rem.starts_with(op));

        if let Some(op) = multi {
            let start = i;
            i += op.len();
            out.push(Token {
                text: op.to_string(),
                start,
                end: i,
                kind: TokKind::Symbol,
            });
            continue;
        }

        // Single-char symbol or UTF-8 char
        let start = i;
        let ch = line[i..].chars().next().unwrap();
        i += ch.len_utf8();
        out.push(Token {
            text: ch.to_string(),
            start,
            end: i,
            kind: TokKind::Symbol,
        });
    }
    out
}

fn is_unary_context(prev: Option<&Token>) -> bool {
    match prev {
        None => true,
        Some(t) => matches!(
            t.text.as_str(),
            "(" | "["
                | "{"
                | ","
                | ";"
                | ":"
                | "="
                | ":="
                | "=>"
                | "->"
                | "<-"
                | "|>"
                | "<|"
                | "+"
                | "-"
                | "*"
                | "/"
                | "%"
                | "&"
                | "|"
                | "^"
                | "<<"
                | ">>"
                | "=="
                | "!="
                | "<"
                | "<="
                | ">"
                | ">="
                | "return"
                | "if"
                | "then"
                | "else"
                | "and"
                | "or"
                | "not"
                | "in"
                | "of"
                | "case"
                | "use"
                | "let"
                | "const"
        ),
    }
}

/// Format a Squid source file with deterministic spacing, LF endings,
/// collapsed blank lines, and trailing newline, preserving comments and AST structure.
pub fn format_source(source: &str) -> String {
    let normalized = source.replace("\r\n", "\n").replace('\r', "\n");
    let mut out_lines: Vec<String> = Vec::new();
    let mut blank_run = 0usize;

    for raw_line in normalized.split('\n') {
        let trimmed_end = raw_line.trim_end_matches([' ', '\t']);
        if trimmed_end.trim().is_empty() {
            if !out_lines.is_empty() && blank_run == 0 {
                out_lines.push(String::new());
                blank_run = 1;
            }
            continue;
        }
        blank_run = 0;

        // Preserve leading indentation (expand tabs to 2 spaces).
        let mut indent = String::new();
        for ch in trimmed_end.chars() {
            if ch == ' ' {
                indent.push(' ');
            } else if ch == '\t' {
                indent.push_str("  ");
            } else {
                break;
            }
        }

        let tokens = lex_line(trimmed_end);
        if tokens.is_empty() {
            continue;
        }

        let mut line_out = indent;
        let mut in_backtick = false;
        let mut prev_prev: Option<&Token> = None;

        for (idx, tok) in tokens.iter().enumerate() {
            let prev = if idx > 0 { Some(&tokens[idx - 1]) } else { None };
            let next = tokens.get(idx + 1);
            let val = tok.text.as_str();

            if let Some(p) = prev {
                let adjacent = p.end == tok.start;
                let pval = p.text.as_str();

                let space = if tok.kind == TokKind::Comment {
                    // Two spaces before inline comments.
                    line_out.push_str("  ");
                    false
                } else if in_backtick && val == "`" {
                    false
                } else if pval == "`" && in_backtick {
                    false
                } else if matches!(val, ")" | "]" | "," | ";") {
                    false
                } else if val == ":" {
                    // Type witness `:value` when adjacent to following token after operator/space
                    !adjacent && next.is_some_and(|n| n.start == tok.end)
                } else if pval == ":" && adjacent && !is_unary_context(prev_prev) {
                    // Keep `a: T` spaced, but `:Type` tight when preceded by space/open
                    true
                } else if pval == ":" && adjacent && is_unary_context(prev_prev) {
                    false
                } else if matches!(pval, "(" | "[") {
                    false
                } else if val == "}" && pval == "{" {
                    false
                } else if val == "." {
                    !adjacent
                } else if pval == "." {
                    !adjacent
                } else if matches!(pval, "#" | "%" | "~" | "&") && val == "[" && adjacent {
                    // Storage type/literal prefixes: #[T], %[T], ~[T], &[T]
                    false
                } else if pval == "*"
                    && adjacent
                    && matches!(val, "#" | "%" | "~" | "(")
                    && is_unary_context(prev_prev)
                {
                    // Shared storage / frozen closure prefixes: *#[T], *%[T], *~[T], *(A -> B)
                    false
                } else if pval == "#" && adjacent && matches!(tok.kind, TokKind::Ident) {
                    // Comptime directives: #for, #if, #fields, #kernel, #process
                    false
                } else if pval == "@" && adjacent {
                    // Intrinsics: @array.fill, @storage.copy
                    false
                } else if pval == "$" && adjacent && matches!(tok.kind, TokKind::Ident) {
                    // Constructor: $Some, $vector.Vec3
                    false
                } else if pval == "^"
                    && adjacent
                    && (is_unary_context(prev_prev) || prev_prev.is_some_and(|pp| pp.end < p.start))
                {
                    // Pinned value pattern `^name` / `[^pinned]` / `$Some ^pinned` and link type `^T`
                    false
                } else if pval == "..." {
                    // Rest / spread binder: `...rest`, `..._` (trailing `,` / `]` handled above)
                    false
                } else if pval == "!" && val == "{" && adjacent {
                    false
                } else if pval == "-" && adjacent && is_unary_context(prev_prev) {
                    // Unary minus: -1, -x, (-42)
                    false
                } else if val == ".." && adjacent {
                    // Preserve `0..n` tight when written tight, or `0 .. n` spaced when written spaced
                    false
                } else if pval == ".." && adjacent {
                    false
                } else if matches!(val, "(" | "[") {
                    !adjacent
                        || matches!(
                            pval,
                            "=" | ":="
                                | "=>"
                                | "->"
                                | "<-"
                                | ","
                                | "{"
                                | "func"
                                | "const"
                                | "let"
                                | "for"
                                | "as"
                                | "`"
                                | "if"
                                | "else"
                                | "return"
                                | "case"
                                | "use"
                                | "and"
                                | "or"
                                | "not"
                        )
                } else {
                    true
                };

                if space {
                    line_out.push(' ');
                }
            }

            if val == "`" {
                in_backtick = !in_backtick;
            }
            line_out.push_str(val);
            prev_prev = prev;
        }

        out_lines.push(line_out);
    }

    while out_lines.last().is_some_and(|l| l.is_empty()) {
        out_lines.pop();
    }
    if out_lines.is_empty() {
        String::new()
    } else {
        let mut res = out_lines.join("\n");
        res.push('\n');
        res
    }
}

fn collect_sq_files(path: &Path, out: &mut Vec<PathBuf>) -> Result<(), String> {
    if path.is_file() {
        out.push(path.to_path_buf());
        return Ok(());
    }
    if path.is_dir() {
        let mut entries: Vec<PathBuf> = fs::read_dir(path)
            .map_err(|e| format!("Failed to read directory {}: {e}", path.display()))?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .collect();
        entries.sort();
        for entry in entries {
            let name = entry.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if name.starts_with('.') || name == "build" || name == "target" || name == "node_modules" {
                continue;
            }
            if entry.is_dir() {
                collect_sq_files(&entry, out)?;
            } else if entry.extension().and_then(|s| s.to_str()) == Some("sq") {
                out.push(entry);
            }
        }
        return Ok(());
    }
    Err(format!("Path does not exist: {}", path.display()))
}

fn verify_parse_with_squidc(tc: &Toolchain, formatted: &str) -> Result<(), String> {
    if tc.squidc.is_none() {
        return Ok(());
    }
    let tmp = crate::make_temp_wasm("fmt").with_extension("sq");
    fs::write(&tmp, formatted).map_err(|e| format!("Failed to write temp parse file: {e}"))?;
    let args = vec!["parse".to_string(), tmp.to_string_lossy().into_owned()];
    let res = run_squidc(tc, &args);
    let _ = fs::remove_file(&tmp);
    match res {
        Ok(r) if r.success => Ok(()),
        Ok(_) => Err("Formatted output failed to parse; file left unchanged".to_string()),
        Err(e) => Err(e),
    }
}

pub fn cmd_fmt(tc: &Toolchain, args: &[String]) -> i32 {
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help") {
        println!(
            "Usage: squid fmt [--check] [--stdout] <FILE.sq|DIR...>\n\n\
             Format Squid source files in place (or verify with --check)."
        );
        return 0;
    }

    let mut check_only = false;
    let mut to_stdout = false;
    let mut paths: Vec<String> = Vec::new();
    for arg in args {
        match arg.as_str() {
            "--check" => check_only = true,
            "--stdout" => to_stdout = true,
            "-h" | "--help" => {
                println!("Usage: squid fmt [--check] [--stdout] <FILE.sq|DIR...>");
                return 0;
            }
            a if a.starts_with('-') => {
                eprintln!("Unknown option for `squid fmt`: {a}");
                return 2;
            }
            _ => paths.push(arg.clone()),
        }
    }

    if paths.is_empty() {
        eprintln!("Usage: squid fmt [--check] [--stdout] <FILE.sq|DIR...>");
        return 2;
    }

    let mut files = Vec::new();
    for p in &paths {
        if let Err(e) = collect_sq_files(Path::new(p), &mut files) {
            eprintln!("{e}");
            return 1;
        }
    }

    let mut unformatted = Vec::new();
    let mut changed = 0usize;

    for file in &files {
        let src = match fs::read_to_string(file) {
            Ok(s) => s,
            Err(e) => {
                eprintln!("Failed to read {}: {e}", file.display());
                return 1;
            }
        };
        let formatted = format_source(&src);
        if to_stdout {
            print!("{formatted}");
            continue;
        }
        if formatted != src {
            if check_only {
                unformatted.push(file.display().to_string());
            } else {
                if let Err(e) = verify_parse_with_squidc(tc, &formatted) {
                    eprintln!("{}: {e}", file.display());
                    return 1;
                }
                if let Err(e) = fs::write(file, &formatted) {
                    eprintln!("Failed to write {}: {e}", file.display());
                    return 1;
                }
                changed += 1;
            }
        }
    }

    if to_stdout {
        return 0;
    }
    if check_only {
        if unformatted.is_empty() {
            println!("{} file(s) formatted cleanly", files.len());
            0
        } else {
            for f in &unformatted {
                eprintln!("needs formatting: {f}");
            }
            1
        }
    } else {
        println!(
            "Formatted {} of {} file(s)",
            changed,
            files.len()
        );
        0
    }
}

#[cfg(test)]
mod tests {
    use super::format_source;

    #[test]
    fn preserves_storage_and_constructors_and_backticks() {
        let src = "func f (xs: own #[U32])-> #[U32] =>\r\n  let y=xs[0]  +  -1\r\n  let z = x `add` y // comment\r\n  return $Some #[1,2,3]\r\n\r\n\r\n";
        let out = format_source(src);
        assert_eq!(
            out,
            "func f (xs: own #[U32]) -> #[U32] =>\n  let y = xs[0] + -1\n  let z = x `add` y  // comment\n  return $Some #[1, 2, 3]\n"
        );
        // Idempotent on second pass.
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn keeps_packed_seq_view_and_comptime_tight() {
        let src = "func g (p: %[U32]) -> (s: ~[U32]) -> (v: &[U32]): #[U32] =>\n  #for f in #fields:\n    let x = @array.fill 4 0u8\n  return #[]\n";
        assert_eq!(format_source(src), src);
    }

    #[test]
    fn formats_collection_destructuring_patterns_and_shared_types() {
        let src = "\
func classify (xs: *#[U32]) -> (ps: *%[U32]) -> (sq: *~[U32]): U32 =>
  for[x,y] in rows:
    acc:=self+x+y
  if let $Some [first,... rest]=opt:
    return first+rest.length
  return case xs of
    []=>0
    [^pinned]=>1
    [a, ... mid, z]=>a+mid.length+z
    [...,last]=>last
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
func classify (xs: *#[U32]) -> (ps: *%[U32]) -> (sq: *~[U32]): U32 =>
  for [x, y] in rows:
    acc := self + x + y
  if let $Some [first, ...rest] = opt:
    return first + rest.length
  return case xs of
    [] => 0
    [^pinned] => 1
    [a, ...mid, z] => a + mid.length + z
    [..., last] => last
"
        );
        assert_eq!(format_source(&out), out);
    }
}
