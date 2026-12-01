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

fn binary_op_prec(tok: &Token, prev: Option<&Token>) -> Option<u8> {
    match tok.text.as_str() {
        "|>" | "<|" => Some(5),
        "or" => Some(20),
        "and" => Some(25),
        "==" | "!=" | "<" | "<=" | ">" | ">=" => Some(30),
        "|" => Some(40),
        "^" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(45)
            }
        }
        "&" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(50)
            }
        }
        "<<" | ">>" | "<<<" | ">>>" => Some(55),
        "+" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(60)
            }
        }
        "-" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(60)
            }
        }
        "*" | "/" | "%" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(70)
            }
        }
        "**" => Some(75),
        _ => None,
    }
}

fn is_bitwise_or_shift_op(text: &str) -> bool {
    matches!(text, "|" | "^" | "&" | "<<" | ">>" | "<<<" | ">>>")
}

fn is_left_expr_boundary(tok: Option<&Token>, in_braces: bool) -> bool {
    match tok {
        // Never treat start-of-line (`None`) as an expression boundary because the line
        // may be a continuation of a multi-line binary expression or function call.
        None => false,
        Some(t) => {
            matches!(
                t.text.as_str(),
                "=" | ":="
                    | "<-"
                    | "=>"
                    | "return"
                    | "if"
                    | "elif"
                    | "while"
                    | "case"
                    | "then"
                    | "else"
                    | "["
                    | ","
                    | ";"
                    | "in"
            ) || (in_braces && t.text == ":")
        }
    }
}

fn is_right_expr_boundary(tok: Option<&Token>, next_line_continues: bool) -> bool {
    match tok {
        None => !next_line_continues,
        Some(t) => matches!(
            t.text.as_str(),
            ":" | "then" | "else" | "of" | "]" | "," | ";" | "}"
        ),
    }
}

fn line_starts_with_continuation(line: &str) -> bool {
    let tokens = lex_line(line);
    let Some(first) = tokens.first() else {
        return false;
    };
    if first.kind == TokKind::Comment {
        return false;
    }
    matches!(
        first.text.as_str(),
        "+" | "-"
            | "*"
            | "/"
            | "%"
            | "**"
            | "<<"
            | ">>"
            | "<<<"
            | ">>>"
            | "&"
            | "^"
            | "|"
            | "=="
            | "!="
            | "<"
            | "<="
            | ">"
            | ">="
            | "and"
            | "or"
            | "|>"
            | "<|"
            | "."
            | ".."
            | "["
            | "("
            | "`"
            | "as"
            | "as!"
    )
}

fn is_keyword_ident(text: &str) -> bool {
    matches!(
        text,
        "func"
            | "io"
            | "let"
            | "const"
            | "var"
            | "return"
            | "if"
            | "elif"
            | "then"
            | "else"
            | "case"
            | "of"
            | "for"
            | "in"
            | "while"
            | "use"
            | "and"
            | "or"
            | "not"
            | "as"
            | "where"
            | "type"
            | "trait"
            | "effect"
            | "implement"
            | "handler"
            | "import"
            | "export"
            | "private"
            | "public"
            | "pub"
            | "own"
            | "comptime"
            | "do"
            | "break"
            | "continue"
            | "yield"
            | "defer"
            | "test"
    )
}

fn is_simple_atom(inner: &[Token]) -> bool {
    if inner.is_empty() {
        return false;
    }
    if inner.len() == 1 {
        let t = &inner[0];
        return match t.kind {
            TokKind::Number | TokKind::StringLit | TokKind::CharLit => true,
            TokKind::Ident => !is_keyword_ident(&t.text),
            _ => false,
        };
    }
    // Allow simple adjacent dotted identifier path `a.b.c`
    if inner.len() % 2 == 1 {
        let mut ok = true;
        for (i, t) in inner.iter().enumerate() {
            if i % 2 == 0 {
                if t.kind != TokKind::Ident || is_keyword_ident(&t.text) {
                    ok = false;
                    break;
                }
            } else if t.text != "." {
                ok = false;
                break;
            }
            if i > 0 && inner[i - 1].end != t.start {
                ok = false;
                break;
            }
        }
        if ok {
            return true;
        }
    }
    false
}

fn can_be_callee_or_prev_arg(tok: Option<&Token>) -> bool {
    let Some(t) = tok else {
        return false;
    };
    match t.kind {
        TokKind::Number | TokKind::StringLit | TokKind::CharLit => true,
        TokKind::Ident => t.text == "not" || !is_keyword_ident(&t.text),
        TokKind::Symbol => matches!(t.text.as_str(), ")" | "]" | "}"),
        TokKind::Comment => false,
    }
}

fn can_start_call_arg(tok: Option<&Token>) -> bool {
    let Some(t) = tok else {
        return false;
    };
    match t.kind {
        TokKind::Number | TokKind::StringLit | TokKind::CharLit => true,
        TokKind::Ident => t.text == "not" || !is_keyword_ident(&t.text),
        TokKind::Symbol => matches!(
            t.text.as_str(),
            "(" | "[" | "{" | "$" | "@" | "#" | "~" | "%" | "`"
        ),
        TokKind::Comment => false,
    }
}

fn find_matching_delims(tokens: &[Token]) -> Option<Vec<Option<usize>>> {
    let mut stack: Vec<(usize, &str)> = Vec::new();
    let mut matches = vec![None; tokens.len()];
    let mut in_backtick = false;
    for (i, t) in tokens.iter().enumerate() {
        if t.text == "`" {
            in_backtick = !in_backtick;
            continue;
        }
        if in_backtick {
            continue;
        }
        match t.text.as_str() {
            "(" | "[" | "{" => stack.push((i, t.text.as_str())),
            ")" | "]" | "}" => {
                let (open_idx, open_ch) = stack.pop()?;
                let ok = matches!(
                    (open_ch, t.text.as_str()),
                    ("(", ")") | ("[", "]") | ("{", "}")
                );
                if !ok {
                    return None;
                }
                matches[open_idx] = Some(i);
                matches[i] = Some(open_idx);
            }
            _ => {}
        }
    }
    if !stack.is_empty() || in_backtick {
        return None;
    }
    Some(matches)
}

/// Find token indices on a line that belong to inline `func`/`io` parameter lists
/// (from `func`/`io` up to matching `=>`) or explicit type annotations (`: Type` / `as Type`).
fn compute_protected_mask(tokens: &[Token]) -> Vec<bool> {
    let n = tokens.len();
    let mut protected = vec![false; n];
    let mut i = 0usize;
    while i < n {
        if matches!(tokens[i].text.as_str(), "func" | "io") {
            // Protect up to matching `=>` at the same delimiter depth
            let mut depth = 0i32;
            let mut j = i;
            while j < n {
                protected[j] = true;
                match tokens[j].text.as_str() {
                    "(" | "[" | "{" => depth += 1,
                    ")" | "]" | "}" => depth -= 1,
                    "=>" if depth == 0 => break,
                    _ => {}
                }
                j += 1;
            }
            i = j + 1;
            continue;
        }
        if matches!(tokens[i].text.as_str(), "as" | "as!") {
            protected[i] = true;
            if i + 1 < n && tokens[i + 1].text == "(" {
                let mut depth = 0i32;
                let mut j = i + 1;
                while j < n {
                    protected[j] = true;
                    match tokens[j].text.as_str() {
                        "(" | "[" | "{" => depth += 1,
                        ")" | "]" | "}" => {
                            depth -= 1;
                            if depth == 0 {
                                break;
                            }
                        }
                        _ => {}
                    }
                    j += 1;
                }
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }
    protected
}

fn find_expr_start(tokens: &[Token]) -> Option<usize> {
    if tokens.is_empty() {
        return None;
    }
    // Lines starting with `|`, `->`, `where`, `#` (except `#if`) are non-expression or directive lines
    if matches!(tokens[0].text.as_str(), "|" | "->" | "where") {
        return None;
    }
    if tokens[0].text == "#" {
        return None;
    }

    let mut head = 0usize;
    while head < tokens.len()
        && matches!(
            tokens[head].text.as_str(),
            "private" | "public" | "pub" | "comptime"
        )
    {
        head += 1;
    }
    if head >= tokens.len() {
        return None;
    }

    let first = tokens[head].text.as_str();
    // Pure declaration / non-expression lines
    if matches!(
        first,
        "import"
            | "export"
            | "type"
            | "struct"
            | "enum"
            | "trait"
            | "effect"
            | "implement"
            | "handler"
            | "test"
            | "extern"
            | "module"
            | "package"
            | "open"
            | "alias"
            | "where"
            | "derive"
    ) {
        return None;
    }

    // Helper: find first occurrence of any target at delimiter depth 0 starting from `from`
    let find_top = |from: usize, targets: &[&str]| -> Option<usize> {
        let mut depth = 0usize;
        for (idx, t) in tokens.iter().enumerate().skip(from) {
            match t.text.as_str() {
                "(" | "[" | "{" => depth += 1,
                ")" | "]" | "}" => depth = depth.saturating_sub(1),
                s if depth == 0 && targets.contains(&s) => return Some(idx),
                _ => {}
            }
        }
        None
    };

    if matches!(first, "func" | "io") {
        // Only normalize the inline body after `=>`
        let arrow = find_top(head + 1, &["=>"])?;
        return if arrow + 1 < tokens.len() {
            Some(arrow + 1)
        } else {
            None
        };
    }

    if matches!(first, "let" | "const" | "var" | "use") {
        let eq = find_top(head + 1, &["=", ":=", "<-"])?;
        return Some(eq + 1);
    }

    if first == "for" {
        let in_idx = find_top(head + 1, &["in"])?;
        return Some(in_idx + 1);
    }

    if matches!(first, "if" | "elif" | "while") {
        if tokens.get(head + 1).is_some_and(|t| t.text == "let") {
            let eq = find_top(head + 2, &["="])?;
            return Some(eq + 1);
        }
        return Some(head);
    }
    if first == "else" && tokens.get(head + 1).is_some_and(|t| t.text == "if") {
        if tokens.get(head + 2).is_some_and(|t| t.text == "let") {
            let eq = find_top(head + 3, &["="])?;
            return Some(eq + 1);
        }
        return Some(head + 1);
    }

    // Case / handler arm `pat => expr`
    if let Some(arrow) = find_top(head, &["=>"]) {
        // Only treat as pattern => body if `func`/`io` doesn't appear before `=>`
        let has_lambda_before = tokens[head..arrow]
            .iter()
            .any(|t| matches!(t.text.as_str(), "func" | "io"));
        if !has_lambda_before {
            return if arrow + 1 < tokens.len() {
                Some(arrow + 1)
            } else {
                None
            };
        }
    }

    // Rebinding statement `lhs := rhs` or `lhs = rhs`
    if let Some(eq) = find_top(head, &[":=", "="]) {
        return Some(eq + 1);
    }

    Some(head)
}

fn remove_redundant_parens_pass(
    tokens: &mut Vec<Token>,
    expr_start: usize,
    next_line_continues: bool,
) -> bool {
    let Some(matching) = find_matching_delims(tokens) else {
        return false;
    };
    let protected = compute_protected_mask(tokens);
    let n = tokens.len();

    // Precompute whether each token index is immediately inside `{ ... }` (nearest enclosing delim)
    let mut delim_stack: Vec<&str> = Vec::new();
    let mut in_braces = vec![false; n];
    for (i, t) in tokens.iter().enumerate() {
        in_braces[i] = delim_stack.last().copied() == Some("{");
        match t.text.as_str() {
            "(" | "[" | "{" => delim_stack.push(t.text.as_str()),
            ")" | "]" | "}" => {
                delim_stack.pop();
            }
            _ => {}
        }
    }

    for open in expr_start..n {
        if tokens[open].text != "(" || protected[open] {
            continue;
        }
        let Some(close) = matching[open] else {
            continue;
        };
        if close <= open + 1 {
            // Unit `()` — never strip
            continue;
        }

        let prev = if open > 0 { Some(&tokens[open - 1]) } else { None };
        let next = tokens.get(close + 1);

        // Rule R1: Redundant double parentheses `(( ... ))`
        if tokens[open + 1].text == "(" && matching[open + 1] == Some(close - 1) {
            let inner_open = open + 1;
            let inner_close = close - 1;
            let attached_prefix = prev.is_some_and(|p| {
                p.end == tokens[open].start && matches!(p.text.as_str(), "*" | ".")
            });
            if attached_prefix {
                // Keep outer parens for `*(...)` / `val.(...)`, strip inner if not unit/tuple
                if inner_close > inner_open + 1 {
                    let mut depth = 0usize;
                    let mut inner_has_comma = false;
                    for t in &tokens[inner_open + 1..inner_close] {
                        match t.text.as_str() {
                            "(" | "[" | "{" => depth += 1,
                            ")" | "]" | "}" => depth = depth.saturating_sub(1),
                            "," if depth == 0 => {
                                inner_has_comma = true;
                                break;
                            }
                            _ => {}
                        }
                    }
                    if !inner_has_comma {
                        tokens.remove(inner_close);
                        tokens.remove(inner_open);
                        return true;
                    }
                }
            } else {
                // Strip outer pair (works even for `((a, b))` -> `(a, b)` and `(())` -> `()`)
                tokens.remove(close);
                tokens.remove(open);
                return true;
            }
        }

        // Never strip if directly attached to prefix like `*(...)`, `val.(...)`, `f(...)`, `0..(...)`
        if let Some(p) = prev {
            if matches!(p.text.as_str(), "*" | "." | "..") && p.end == tokens[open].start {
                continue;
            }
            if p.end == tokens[open].start && matches!(p.kind, TokKind::Ident) {
                continue;
            }
            if matches!(p.text.as_str(), "." | "..") {
                continue;
            }
        }
        // Never strip if followed by `.`, `..`, `[`, `as`, `as!`, or backtick
        if let Some(nx) = next
            && matches!(nx.text.as_str(), "." | ".." | "[" | "as" | "as!" | "`")
        {
            continue;
        }

        let inner = &tokens[open + 1..close];

        // Operator-as-value `(+)` / `(==)` — never strip
        if inner.len() == 1 && inner[0].kind == TokKind::Symbol {
            continue;
        }

        // Scan top-level tokens inside `(open..close)` (depth 0 relative to inner)
        let mut depth = 0usize;
        let mut has_comma = false;
        let mut has_disallowed_inner = false;
        let mut has_bitwise_or_shift = false;
        let mut has_backtick = false;
        let mut inner_min_prec: Option<u8> = None;

        for (k, t) in inner.iter().enumerate() {
            if t.text == "`" {
                has_backtick = true;
                break;
            }
            match t.text.as_str() {
                "(" | "[" | "{" => depth += 1,
                ")" | "]" | "}" => depth = depth.saturating_sub(1),
                _ if depth == 0 => {
                    let s = t.text.as_str();
                    if s == "," {
                        has_comma = true;
                    }
                    if matches!(
                        s,
                        ":" | "=>"
                            | "->"
                            | "<-"
                            | "="
                            | ":="
                            | "where"
                            | "func"
                            | "io"
                            | "let"
                            | "const"
                            | "case"
                            | "of"
                            | "if"
                            | "elif"
                            | "then"
                            | "else"
                            | "for"
                            | "while"
                            | "use"
                            | "return"
                            | "do"
                            | "handler"
                            | ".."
                            | "..."
                    ) {
                        has_disallowed_inner = true;
                    }
                    let inner_prev = if k > 0 { Some(&inner[k - 1]) } else { None };
                    if let Some(prec) = binary_op_prec(t, inner_prev) {
                        if is_bitwise_or_shift_op(s) {
                            has_bitwise_or_shift = true;
                        }
                        inner_min_prec = Some(match inner_min_prec {
                            Some(cur) => cur.min(prec),
                            None => prec,
                        });
                    }
                }
                _ => {}
            }
        }

        if has_comma || has_disallowed_inner || has_backtick {
            continue;
        }

        let starts_with_unary_minus = inner[0].text == "-";

        // Unary minus `(-x)` / `(-2.0)` is ONLY safe to strip at explicit statement/binding boundaries
        if starts_with_unary_minus {
            let safe_left = prev.is_some_and(|p| {
                matches!(
                    p.text.as_str(),
                    "=" | ":=" | "<-" | "=>" | "return" | "[" | "," | ";"
                )
            });
            let safe_right = is_right_expr_boundary(next, next_line_continues);
            if safe_left && safe_right && inner_min_prec.is_none() {
                tokens.remove(close);
                tokens.remove(open);
                return true;
            }
            continue;
        }

        // Rule R2: Whole-expression parens between left and right boundaries
        // e.g., `return (a + b)`, `let x = (a + b)`, `if (x > 0):`, `xs[(i + 1)]`, `case (opt) of`
        if is_left_expr_boundary(prev, in_braces[open])
            && is_right_expr_boundary(next, next_line_continues)
        {
            tokens.remove(close);
            tokens.remove(open);
            return true;
        }

        // Rule R3: Single simple atom in parens `(x)` / `(42)` / `(xs.length)`
        if is_simple_atom(inner) {
            // Avoid stripping at start of line when next line continues, or after unary `-`
            let prev_is_unary_minus = prev.is_some_and(|p| {
                p.text == "-" && is_unary_context(open.checked_sub(2).and_then(|k| tokens.get(k)))
            });
            if !prev_is_unary_minus && !(next.is_none() && next_line_continues) {
                tokens.remove(close);
                tokens.remove(open);
                return true;
            }
        }

        // Rule R4: Strictly higher-precedence binary expression inside looser binary expression
        // e.g., `(a * b) + c` -> `a * b + c`, `(a + b) == c` -> `a + b == c`, `(a == b) and (c == d)` -> `a == b and c == d`
        if let Some(in_prec) = inner_min_prec
            && !has_bitwise_or_shift
            && !can_be_callee_or_prev_arg(prev)
            && !can_start_call_arg(next)
        {
            let prev_prev = open.checked_sub(2).and_then(|k| tokens.get(k));
            let prev_ok_and_prec = match prev {
                None => None,
                Some(p) if is_left_expr_boundary(Some(p), in_braces[open]) || p.text == "(" => {
                    Some((0u8, false, false))
                }
                Some(p) => binary_op_prec(p, prev_prev)
                    .map(|pr| (pr, is_bitwise_or_shift_op(&p.text), p.text == "or")),
            };
            let next_ok_and_prec = match next {
                None if !next_line_continues => Some((0u8, false, false)),
                None => None,
                Some(nx) if is_right_expr_boundary(Some(nx), false) || nx.text == ")" => {
                    Some((0u8, false, false))
                }
                Some(nx) => binary_op_prec(nx, Some(&tokens[close]))
                    .map(|pr| (pr, is_bitwise_or_shift_op(&nx.text), nx.text == "or")),
            };
            if let (Some((lp, l_bit, l_or)), Some((rp, r_bit, r_or))) =
                (prev_ok_and_prec, next_ok_and_prec)
            {
                let outer_prec = lp.max(rp);
                // Keep parens when adjacent to bitwise/shift ops or `and` inside `or`
                let adjacent_bitwise = l_bit || r_bit;
                let and_inside_or = in_prec == 25 && (l_or || r_or);
                if outer_prec > 0 && in_prec > outer_prec && !adjacent_bitwise && !and_inside_or {
                    tokens.remove(close);
                    tokens.remove(open);
                    return true;
                }
            }
        }
    }

    false
}

fn synthetic_lparen() -> Token {
    Token {
        text: "(".to_string(),
        start: usize::MAX - 1,
        end: usize::MAX - 1,
        kind: TokKind::Symbol,
    }
}

fn synthetic_rparen() -> Token {
    Token {
        text: ")".to_string(),
        start: usize::MAX,
        end: usize::MAX,
        kind: TokKind::Symbol,
    }
}

fn is_flat_boundary(tok: &Token, min_prec: u8, prev: Option<&Token>) -> bool {
    if matches!(
        tok.text.as_str(),
        "=" | ":="
            | "<-"
            | "=>"
            | "->"
            | ":"
            | ","
            | ";"
            | ".."
            | "..."
            | "return"
            | "if"
            | "elif"
            | "then"
            | "else"
            | "while"
            | "case"
            | "of"
            | "for"
            | "in"
            | "let"
            | "const"
            | "var"
            | "use"
            | "func"
            | "io"
            | "where"
    ) {
        return true;
    }
    if let Some(p) = binary_op_prec(tok, prev)
        && p < min_prec
    {
        return true;
    }
    false
}

/// Group a flat slice of items (where delimited subtrees are single opaque items)
/// by wrapping each operand of `outer_ops` that contains any operator in `inner_ops`
/// in synthetic `(` ... `)`.
fn wrap_mixed_ops_in_items(
    items: Vec<Vec<Token>>,
    outer_ops: &[&str],
    inner_ops: &[&str],
    min_boundary_prec: u8,
) -> Vec<Vec<Token>> {
    let is_single_tok = |item: &[Token], ops: &[&str]| -> bool {
        item.len() == 1 && ops.contains(&item[0].text.as_str())
    };
    let is_binary_single = |idx: usize, item: &[Token], items: &[Vec<Token>]| -> bool {
        if item.len() != 1 {
            return false;
        }
        let prev_tok = idx.checked_sub(1).and_then(|p| items[p].last());
        binary_op_prec(&item[0], prev_tok).is_some()
    };

    let mut out: Vec<Vec<Token>> = Vec::with_capacity(items.len());
    let mut seg_start = 0usize;
    let n = items.len();

    while seg_start < n {
        // Check if current item is a boundary token
        let prev_tok = seg_start.checked_sub(1).and_then(|p| items[p].last());
        if items[seg_start].len() == 1
            && is_flat_boundary(&items[seg_start][0], min_boundary_prec, prev_tok)
        {
            out.push(items[seg_start].clone());
            seg_start += 1;
            continue;
        }

        // Collect segment up to next boundary
        let mut seg_end = seg_start;
        while seg_end < n {
            let p_tok = seg_end.checked_sub(1).and_then(|p| items[p].last());
            if items[seg_end].len() == 1
                && is_flat_boundary(&items[seg_end][0], min_boundary_prec, p_tok)
            {
                break;
            }
            seg_end += 1;
        }

        let seg = &items[seg_start..seg_end];
        let has_outer = seg.iter().enumerate().any(|(k, it)| {
            is_single_tok(it, outer_ops) && is_binary_single(seg_start + k, it, &items)
        });
        let has_inner = seg.iter().enumerate().any(|(k, it)| {
            is_single_tok(it, inner_ops) && is_binary_single(seg_start + k, it, &items)
        });

        if has_outer && has_inner {
            // Split segment by `outer_ops` and wrap chunks that contain `inner_ops`
            let mut chunk_start = 0usize;
            while chunk_start < seg.len() {
                let mut chunk_end = chunk_start;
                while chunk_end < seg.len()
                    && !(is_single_tok(&seg[chunk_end], outer_ops)
                        && is_binary_single(seg_start + chunk_end, &seg[chunk_end], &items))
                {
                    chunk_end += 1;
                }
                let chunk = &seg[chunk_start..chunk_end];
                let chunk_has_inner = chunk.iter().enumerate().any(|(k, it)| {
                    is_single_tok(it, inner_ops)
                        && is_binary_single(seg_start + chunk_start + k, it, &items)
                });
                if chunk_has_inner && !chunk.is_empty() {
                    let mut wrapped = Vec::new();
                    wrapped.push(synthetic_lparen());
                    for it in chunk {
                        wrapped.extend(it.iter().cloned());
                    }
                    wrapped.push(synthetic_rparen());
                    out.push(wrapped);
                } else {
                    for it in chunk {
                        out.push(it.clone());
                    }
                }
                if chunk_end < seg.len() {
                    out.push(seg[chunk_end].clone());
                    chunk_start = chunk_end + 1;
                } else {
                    break;
                }
            }
        } else {
            for it in seg {
                out.push(it.clone());
            }
        }

        seg_start = seg_end;
    }

    out
}

fn insert_clarity_parens_slice(tokens: &[Token]) -> Vec<Token> {
    let Some(matching) = find_matching_delims(tokens) else {
        return tokens.to_vec();
    };
    let protected = compute_protected_mask(tokens);

    // Group tokens into top-level items: either a single token or a full `(...)`/`[...]`/`{...}` group
    // (recursing into non-protected delimiter groups first).
    let mut items: Vec<Vec<Token>> = Vec::new();
    let mut i = 0usize;
    while i < tokens.len() {
        if protected[i] {
            items.push(vec![tokens[i].clone()]);
            i += 1;
            continue;
        }
        if matches!(tokens[i].text.as_str(), "(" | "[" | "{")
            && let Some(close) = matching[i]
        {
            let mut group = Vec::with_capacity(close - i + 1);
            group.push(tokens[i].clone());
            // Do not insert parens inside `*(...)` type-like closure or `(x: T)` annotations
            let inner = &tokens[i + 1..close];
            let is_frozen_or_annot = (i > 0
                && tokens[i].text == "("
                && tokens[i - 1].text == "*"
                && tokens[i - 1].end == tokens[i].start)
                || (tokens[i].text == "(" && inner.iter().any(|t| t.text == ":" || t.text == "->"));
            if is_frozen_or_annot {
                group.extend_from_slice(inner);
            } else {
                group.extend(insert_clarity_parens_slice(inner));
            }
            group.push(tokens[close].clone());
            items.push(group);
            i = close + 1;
            continue;
        }
        items.push(vec![tokens[i].clone()]);
        i += 1;
    }

    // Apply clarity paren rules from tightest to loosest:
    // 1. Shift (`<<`, `>>`, `<<<`, `>>>`, prec 55) mixed with binary `+`/`-` (prec 60)
    items = wrap_mixed_ops_in_items(items, &["<<", ">>", "<<<", ">>>"], &["+", "-"], 55);
    // 2. Bitwise XOR `^` (prec 45) mixed with `&` (prec 50)
    items = wrap_mixed_ops_in_items(items, &["^"], &["&"], 45);
    // 3. Bitwise OR `|` (prec 40) mixed with `^` / `&` (prec 45 / 50)
    items = wrap_mixed_ops_in_items(items, &["|"], &["^", "&"], 40);
    // 4. Logical `or` (prec 20) mixed with `and` (prec 25)
    items = wrap_mixed_ops_in_items(items, &["or"], &["and"], 20);

    items.into_iter().flatten().collect()
}

fn normalize_line_parens(mut tokens: Vec<Token>, next_line_continues: bool) -> Vec<Token> {
    if tokens.is_empty() {
        return tokens;
    }
    let trailing_comment = if tokens.last().is_some_and(|t| t.kind == TokKind::Comment) {
        tokens.pop()
    } else {
        None
    };

    if !tokens.is_empty() && find_matching_delims(&tokens).is_some() {
        if let Some(expr_start) = find_expr_start(&tokens) {
            // Pass 1: Remove redundant / unnecessary parentheses to fixed point
            for _ in 0..32 {
                if !remove_redundant_parens_pass(&mut tokens, expr_start, next_line_continues) {
                    break;
                }
            }
            // Pass 2: Insert necessary / clarity parentheses in the expression suffix
            if expr_start < tokens.len() {
                let mut rebuilt = tokens[..expr_start].to_vec();
                rebuilt.extend(insert_clarity_parens_slice(&tokens[expr_start..]));
                tokens = rebuilt;
            }
        }
    }

    if let Some(c) = trailing_comment {
        tokens.push(c);
    }
    tokens
}

/// Format a Squid source file with deterministic spacing, LF endings,
/// collapsed blank lines, normalized parentheses, and trailing newline,
/// preserving comments and AST structure.
pub fn format_source(source: &str) -> String {
    let normalized = source.replace("\r\n", "\n").replace('\r', "\n");
    let raw_lines: Vec<&str> = normalized.split('\n').collect();
    let mut out_lines: Vec<String> = Vec::new();
    let mut blank_run = 0usize;
    let mut non_expr_block_indent: Option<usize> = None;
    let mut in_func_header = false;

    for (line_idx, raw_line) in raw_lines.iter().enumerate() {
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

        let mut tokens = lex_line(trimmed_end);
        if tokens.is_empty() {
            continue;
        }

        let indent_len = indent.len();
        if let Some(block_indent) = non_expr_block_indent
            && indent_len <= block_indent
        {
            non_expr_block_indent = None;
        }

        let code_tokens: Vec<&Token> = tokens
            .iter()
            .filter(|t| t.kind != TokKind::Comment)
            .collect();
        let mut head = 0usize;
        while head < code_tokens.len()
            && matches!(
                code_tokens[head].text.as_str(),
                "private" | "public" | "pub" | "comptime"
            )
        {
            head += 1;
        }
        let first_kw = code_tokens.get(head).map(|t| t.text.as_str());

        if let Some(kw) = first_kw {
            if matches!(
                kw,
                "type" | "struct" | "enum" | "trait" | "effect" | "import" | "export"
            ) {
                non_expr_block_indent = Some(indent_len);
                in_func_header = false;
            } else if matches!(kw, "func" | "io") {
                let has_arrow = code_tokens.iter().any(|t| t.text == "=>");
                in_func_header = !has_arrow;
            }
        }

        let skip_parens = non_expr_block_indent.is_some()
            || (in_func_header && !code_tokens.iter().any(|t| t.text == "=>"));

        if in_func_header && code_tokens.iter().any(|t| t.text == "=>") {
            in_func_header = false;
        }

        if !skip_parens {
            let next_non_blank = raw_lines[line_idx + 1..]
                .iter()
                .find(|l| !l.trim().is_empty())
                .copied();
            let next_line_continues =
                next_non_blank.is_some_and(line_starts_with_continuation);
            tokens = normalize_line_parens(tokens, next_line_continues);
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
                } else if pval == "?"
                    && tok.kind == TokKind::Ident
                    && next.is_some_and(|n| n.text == ";")
                    && prev_prev.is_some_and(|t| t.text == "[")
                    && idx >= 3
                    && tokens[idx - 3].text == "#"
                {
                    // Length binder in #[?n; T].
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
    fn keeps_array_length_binders_tight() {
        let source = "func keep (xs: own #[?n; a]): #[? n; a] => return xs\n";
        assert_eq!(format_source(source), source.replace("? n", "?n"));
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

    #[test]
    fn removes_redundant_parentheses_safely() {
        let src = "\
func demo (x: U32) -> (y: U32): U32 =>
  let a = ((x + 1))
  let b = (x * y) + 2
  let c = (x + 1) == (y + 2)
  let d = (x == 1) and (y == 2)
  let e = xs[(x + 1)]
  let f = add (x) (42)
  if (x > 0):
    return (a + b)
  return (x)
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
func demo (x: U32) -> (y: U32): U32 =>
  let a = x + 1
  let b = x * y + 2
  let c = x + 1 == y + 2
  let d = x == 1 and y == 2
  let e = xs[x + 1]
  let f = add x 42
  if x > 0:
    return a + b
  return x
"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn preserves_required_parentheses() {
        let src = "\
func keep (f: *(U32 -> U32)) -> (x: F32) -> (xs: #[U32]): (U32, U32) =>
  let a = F32.abs (-2.0)
  let b = f (1 + 2)
  let c = (1 + 2) * 3
  let d = (1 + 2).to_f32
  let e = not (x == 0.0)
  let g = (+)
  let h = (a == b) == true
  let i = (x & mask) == 0
  let j = val.(field)
  let k = ()
  let l = (1, 2)
  let m = (a - b) - c
  let n = -(a + b)
  return (1, 2)
";
        let out = format_source(src);
        assert_eq!(out, src);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn preserves_parentheses_across_multiline_continuations() {
        let src = "\
func is_ws (value: U32): Bool => return
  (value >= 9 and value <= 13)
  or value == 0x20

func mul (a: U32) -> (b: U32) -> (c: U32): U32 =>
  let x = (a + b)
    * c
  return x
";
        assert_eq!(format_source(src), src);
    }

    #[test]
    fn inserts_clarity_parentheses_for_mixed_precedence() {
        let src = "\
func prec (a: U32) -> (b: U32) -> (c: U32) -> (p: Bool) -> (q: Bool) -> (r: Bool): U32 =>
  let s1 = a << b + c
  let s2 = a + b << c
  let s3 = a + b * 2 >> c - 1
  let b1 = a | b & c
  let b2 = a ^ b & c
  if p or q and r:
    return s1 + s2 + s3 + b1 + b2
  if p and q or r and p:
    return 1
  return 0
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
func prec (a: U32) -> (b: U32) -> (c: U32) -> (p: Bool) -> (q: Bool) -> (r: Bool): U32 =>
  let s1 = a << (b + c)
  let s2 = (a + b) << c
  let s3 = (a + b * 2) >> (c - 1)
  let b1 = a | (b & c)
  let b2 = a ^ (b & c)
  if p or (q and r):
    return s1 + s2 + s3 + b1 + b2
  if (p and q) or (r and p):
    return 1
  return 0
"
        );
        assert_eq!(format_source(&out), out);
    }
}
