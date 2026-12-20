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
    Borrow,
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
        // Byte strings keep the prefix attached.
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
        // Template strings ($"...") keep the prefix attached and skip nested quotes inside {...}.
        if b == b'$' && i + 1 < n && bytes[i + 1] == b'"' {
            let start = i;
            fn scan_template(bytes: &[u8], start: usize, depth: u32) -> usize {
                let n = bytes.len();
                let mut i = start + 2;
                let mut brace_depth = 0u32;
                while i < n {
                    let ch = bytes[i];
                    if brace_depth == 0 {
                        if ch == b'\\' && i + 1 < n {
                            i += 2;
                        } else if matches!(ch, b'{' | b'}')
                            && i + 1 < n
                            && bytes[i + 1] == ch
                        {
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
                        i = scan_template(bytes, i, depth + 1);
                    } else if ch == b'"' {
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
                    } else if ch == b'\'' {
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
                    } else {
                        i += 1;
                    }
                }
                i
            }
            i = scan_template(bytes, start, 0);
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
        let start = i;
        i += crate::lint::symbol_len(&line[i..]);
        let kind = if &line[start..i] == "&"
            && out.last().is_some_and(|prev| prev.end < start)
            && bytes.get(i).is_some_and(|&next| is_ident_start(next))
        {
            TokKind::Borrow
        } else {
            TokKind::Symbol
        };
        out.push(Token {
            text: line[start..i].to_string(),
            start,
            end: i,
            kind,
        });
    }
    out
}

fn find_comprehension_bar(inner: &[Token]) -> Option<usize> {
    let mut depth = 0i32;
    let mut bar_idx: Option<usize> = None;
    for (idx, t) in inner.iter().enumerate() {
        match t.text.as_str() {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => depth -= 1,
            "|" if depth == 0 && bar_idx.is_none() => bar_idx = Some(idx),
            "<-" if depth == 0 && bar_idx.is_some() => return bar_idx,
            _ => {}
        }
    }
    None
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
                | "<~"
                | "|>"
                | "<|"
                | "<$>"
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
                | ".."
                | "..="
                | "..<"
                | "=="
                | "!="
                | "<"
                | "<="
                | ">"
                | ">="
                | "return"
                | "break"
                | "if"
                | "then"
                | "else"
                | "while"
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
        "==" | "!=" | "<" | "<=" | ">" | ">=" | "<$>" => Some(30),
        "|" => Some(40),
        "^" => {
            if is_unary_context(prev) {
                None
            } else {
                Some(45)
            }
        }
        "&" => {
            if tok.kind == TokKind::Borrow || is_unary_context(prev) {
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
    matches!(text, "|" | "^" | "&" | "<<" | ">>")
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
                    | "<~"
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
            | "<$>"
            | "."
            | ".."
            | "..="
            | "..<"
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
            | "pub"
            | "own"
            | "comptime"
            | "do"
            | "produce"
            | "break"
            | "continue"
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
        TokKind::Borrow | TokKind::Comment => false,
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
        TokKind::Borrow => true,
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
            "pub" | "comptime"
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
        let eq = find_top(head + 1, &["=", ":=", "<-", "<~"])?;
        return Some(eq + 1);
    }

    if first == "for" {
        let in_idx = find_top(head + 1, &["in"])?;
        return Some(in_idx + 1);
    }

    if matches!(first, "if" | "elif" | "while") {
        let mut cursor = head + 1;
        if first == "while"
            && tokens
                .get(cursor)
                .is_some_and(|t| t.text == "[" && t.start == tokens[head].end)
            && let Some(close_rel) = tokens[cursor + 1..].iter().position(|t| t.text == "]")
        {
            cursor += close_rel + 2;
        }
        if tokens.get(cursor).is_some_and(|t| t.text == "let") {
            let eq = find_top(cursor + 1, &["="])?;
            return Some(eq + 1);
        }
        return Some(head);
    }
    if first == "else" {
        if tokens.get(head + 1).is_some_and(|t| t.text == "if") {
            if tokens.get(head + 2).is_some_and(|t| t.text == "let") {
                let eq = find_top(head + 3, &["="])?;
                return Some(eq + 1);
            }
            return Some(head + 1);
        }
        if tokens.get(head + 1).is_some_and(|t| t.text == "let") {
            let eq = find_top(head + 2, &["="])?;
            return Some(eq + 1);
        }
        return Some(head);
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
            if matches!(p.text.as_str(), "*" | "." | ".." | "..=" | "..<") && p.end == tokens[open].start {
                continue;
            }
            if p.end == tokens[open].start && matches!(p.kind, TokKind::Ident) {
                continue;
            }
            if matches!(p.text.as_str(), "." | ".." | "..=" | "..<") {
                continue;
            }
        }
        // Never strip if followed by `.`, `..`, `..=`, `..<`, `[`, `as`, `as!`, or backtick
        if let Some(nx) = next
            && matches!(nx.text.as_str(), "." | ".." | "..=" | "..<" | "[" | "as" | "as!" | "`")
        {
            continue;
        }

        let inner = &tokens[open + 1..close];

        // Operator-as-value `(+)` / `(==)` and operator sections `(op rhs)` / `(lhs op)` — never strip
        if inner.len() == 1 && inner[0].kind == TokKind::Symbol {
            continue;
        }
        let starts_with_section_op = (inner[0].kind == TokKind::Symbol
            && !matches!(
                inner[0].text.as_str(),
                "(" | "[" | "{" | "-" | "~" | "$" | "@" | "#" | "%" | ":" | "."
            )
            && !(matches!(inner[0].text.as_str(), "&" | "^")
                && inner.get(1).is_some_and(|n| inner[0].end == n.start)))
            || (inner[0].text == "$" && inner.get(1).is_some_and(|n| inner[0].end < n.start))
            || inner[0].text == "`"
            || matches!(inner[0].text.as_str(), "and" | "or");
        let ends_with_section_op = inner.last().is_some_and(|last| {
            (last.kind == TokKind::Symbol
                && !matches!(last.text.as_str(), ")" | "]" | "}" | "." | ","))
                || matches!(last.text.as_str(), "and" | "or" | "`")
        });
        if starts_with_section_op || ends_with_section_op {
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
                            | "<~"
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
                            | "produce"
                            | "handler"
                            | ".."
                            | "..="
                            | "..<"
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
                    "=" | ":=" | "<-" | "<~" | "=>" | "return" | "[" | "," | ";"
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
            | "<~"
            | "=>"
            | "->"
            | ":"
            | ","
            | ";"
            | ".."
            | "..="
            | "..<"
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
            } else if tokens[i].text == "["
                && let Some(bar_idx) = find_comprehension_bar(inner)
            {
                group.extend(insert_clarity_parens_slice(&inner[..bar_idx]));
                group.push(inner[bar_idx].clone());
                group.extend(insert_clarity_parens_slice(&inner[bar_idx + 1..]));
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
    // 1. Shift (`<<`, `>>`, prec 55) mixed with binary `+`/`-` (prec 60)
    items = wrap_mixed_ops_in_items(items, &["<<", ">>"], &["+", "-"], 55);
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

const MAX_LINE_WIDTH: usize = 100;

fn count_leading_spaces(line: &str) -> usize {
    let mut n = 0usize;
    for ch in line.chars() {
        if ch == ' ' {
            n += 1;
        } else if ch == '\t' {
            n += 2;
        } else {
            break;
        }
    }
    n
}

fn find_receive_bar_indices(tokens: &[Token]) -> Vec<bool> {
    let mut is_recv = vec![false; tokens.len()];
    let mut i = 0usize;
    while i < tokens.len() {
        if tokens[i].text == "|" && tokens[i].kind != TokKind::Comment {
            let prev = if i > 0 { Some(&tokens[i - 1]) } else { None };
            let next = tokens.get(i + 1);
            if is_unary_context(prev)
                && next.is_some_and(|n| n.kind != TokKind::Comment && n.start == tokens[i].end)
            {
                let mut depth = 0i32;
                let mut j = i + 1;
                while j < tokens.len() {
                    if tokens[j].kind == TokKind::Comment {
                        break;
                    }
                    match tokens[j].text.as_str() {
                        "(" | "[" | "{" => depth += 1,
                        ")" | "]" | "}" => {
                            if depth == 0 {
                                break;
                            }
                            depth -= 1;
                        }
                        "|" if depth == 0 => {
                            if tokens[j - 1].end == tokens[j].start {
                                is_recv[i] = true;
                                is_recv[j] = true;
                            }
                            i = j;
                            break;
                        }
                        _ => {}
                    }
                    j += 1;
                }
            }
        }
        i += 1;
    }
    is_recv
}

/// Returns true when `[` at `open_idx` (adjacent to `return` / `for` / `break` / `continue`)
/// is an attached control-flow label or target such as `return[do]`, `for[outer] i in xs:`,
/// `break[outer]`, or `continue[outer]` — rather than a collection destructuring pattern like
/// `for[x, y] in rows:` or `for[x] in rows:`.
fn is_attached_control_flow_label(tokens: &[Token], open_idx: usize, kw: &str) -> bool {
    let mut i = open_idx + 1;
    if i >= tokens.len() || tokens[i].kind != TokKind::Ident {
        return false;
    }
    i += 1;
    while i + 1 < tokens.len() && tokens[i].text == "." && tokens[i + 1].kind == TokKind::Ident {
        i += 2;
    }
    if i >= tokens.len() || tokens[i].text != "]" {
        return false;
    }
    if kw == "for" && tokens.get(i + 1).is_some_and(|t| t.text == "in") {
        return false;
    }
    true
}

// A bare use applies its callee to a type witness. Only a binding arrow
// makes the colon after the name a parameter annotation.
fn use_witness(tokens: &[Token], colon: usize) -> bool {
    colon >= 2 && tokens[colon - 2].text == "use"
        && !tokens[colon + 1..].iter().any(|t| matches!(t.text.as_str(), "<-" | "<~"))
}

fn format_tokens_spacing(tokens: &[Token]) -> String {
    let recv_bars = find_receive_bar_indices(tokens);
    let mut line_out = String::new();
    let mut in_backtick = false;
    let mut in_recv = false;
    let mut prev_prev: Option<&Token> = None;

    for (idx, tok) in tokens.iter().enumerate() {
        let prev = if idx > 0 { Some(&tokens[idx - 1]) } else { None };
        let next = tokens.get(idx + 1);
        let val = tok.text.as_str();

        if let Some(p) = prev {
            let adjacent = p.end == tok.start;
            let pval = p.text.as_str();

            let space = if tok.kind == TokKind::Comment {
                line_out.push_str("  ");
                false
            } else if in_backtick && val == "`" {
                false
            } else if pval == "`" && in_backtick {
                false
            } else if in_recv && val == "|" && recv_bars[idx] {
                false
            } else if pval == "|" && recv_bars[idx - 1] && in_recv {
                false
            } else if matches!(val, ")" | "]" | "," | ";") {
                false
            } else if val == ":" {
                // Type witness `:value` when adjacent to following token after operator/space
                next.is_some_and(|n| n.start == tok.end) && (!adjacent || use_witness(tokens, idx))
            } else if pval == ":" && adjacent {
                !is_unary_context(prev_prev) && !use_witness(tokens, idx - 1)
            } else if matches!(pval, "(" | "[") {
                false
            } else if val == "}" && pval == "{" {
                false
            } else if val == "." {
                !adjacent
            } else if pval == "." {
                !adjacent
            } else if matches!(pval, "#" | "%" | "~" | "&") && val == "[" && adjacent {
                false
            } else if pval == "*"
                && adjacent
                && matches!(val, "#" | "%" | "~" | "(")
                && is_unary_context(prev_prev)
            {
                false
            } else if pval == "#" && adjacent && matches!(tok.kind, TokKind::Ident) {
                false
            } else if pval == "@" && adjacent {
                false
            } else if pval == "$" && adjacent && matches!(tok.kind, TokKind::Ident) {
                false
            } else if pval == "^"
                && adjacent
                && (is_unary_context(prev_prev) || prev_prev.is_some_and(|pp| pp.end < p.start))
            {
                false
            } else if pval == "?"
                && tok.kind == TokKind::Ident
                && next.is_some_and(|n| n.text == ";")
                && prev_prev.is_some_and(|t| t.text == "[")
                && idx >= 3
                && tokens[idx - 3].text == "#"
            {
                false
            } else if pval == "..." {
                false
            } else if pval == "!" && val == "{" && adjacent {
                false
            } else if matches!(pval, "-" | "~") && adjacent && is_unary_context(prev_prev) {
                false
            } else if pval == "&"
                && adjacent
                && (p.kind == TokKind::Borrow || is_unary_context(prev_prev))
            {
                // A borrow prefix stays attached to its operand.
                false
            } else if matches!(pval, "..=" | "..<") && val == "-" {
                // Keep the lexer from merging the range suffix into =- or <-.
                true
            } else if matches!(val, ".." | "..=" | "..<") || matches!(pval, ".." | "..=" | "..<") {
                // Canonical tight range syntax: `0..n`, `0..=255`, `0..<n`, `'a'..='z'`, `-10..= -1`.
                false
            } else if matches!(pval, "return" | "for" | "while" | "break" | "continue")
                && val == "["
                && adjacent
                && is_attached_control_flow_label(tokens, idx, pval)
            {
                false
            } else if matches!(val, "(" | "[") {
                !adjacent
                    || matches!(
                        pval,
                        "=" | ":="
                            | "=>"
                            | "->"
                            | "<-"
                            | "<~"
                            | "|>"
                            | "<|"
                            | ","
                            | "{"
                            | "func"
                            | "const"
                            | "let"
                            | "for"
                            | "while"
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
        if val == "|" && recv_bars[idx] {
            in_recv = !in_recv;
        }
        line_out.push_str(val);
        prev_prev = prev;
    }

    line_out
}

fn line_ends_with_suite_opener(code_tokens: &[&Token], next_first_tok: Option<&str>) -> bool {
    let Some(last) = code_tokens.last() else {
        return false;
    };
    match last.text.as_str() {
        ":" | "of" => true,
        "=>" => {
            if next_first_tok == Some("type") {
                return false;
            }
            !code_tokens
                .iter()
                .any(|t| matches!(t.text.as_str(), "forall" | "exists"))
        }
        _ => false,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum FrameKind {
    Root,
    Suite,
    Continuation,
    Delim,
}

#[derive(Clone, Copy, Debug)]
struct IndentFrame {
    orig_indent: usize,
    canon_indent: usize,
    owner_canon: usize,
    delim_depth: usize,
    kind: FrameKind,
}

/// Normalize indentation to strict 2-space block steps mirroring Squid's lexer
/// layout rules (`:`, `of`, `=>` suites, multiline delimiters, and continuations).
/// Never column-aligns `case` arms or continuation lines to expression columns.
fn normalize_indentation(lines: Vec<String>) -> Vec<String> {
    let mut parsed: Vec<(usize, String, Vec<Token>)> = Vec::with_capacity(lines.len());
    for line in lines {
        if line.trim().is_empty() {
            parsed.push((0, String::new(), Vec::new()));
        } else {
            let orig = count_leading_spaces(&line);
            let trimmed = line.trim().to_string();
            let toks = lex_line(&trimmed);
            parsed.push((orig, trimmed, toks));
        }
    }

    let mut frames: Vec<IndentFrame> = vec![IndentFrame {
        orig_indent: 0,
        canon_indent: 0,
        owner_canon: 0,
        delim_depth: 0,
        kind: FrameKind::Root,
    }];
    let mut delim_depth = 0usize;
    let mut prev_was_suite = false;
    let mut prev_code_orig = 0usize;
    let mut prev_code_canon = 0usize;
    let mut out: Vec<String> = Vec::with_capacity(parsed.len());

    for i in 0..parsed.len() {
        let (orig, ref trimmed, ref toks) = parsed[i];
        if trimmed.is_empty() {
            out.push(String::new());
            continue;
        }
        let code_tokens: Vec<&Token> = toks
            .iter()
            .filter(|t| t.kind != TokKind::Comment)
            .collect();

        // Comment-only line.
        if code_tokens.is_empty() {
            let canon = if trimmed.starts_with("//!") && orig == 0 {
                0
            } else if prev_was_suite && orig > prev_code_orig {
                prev_code_canon + 2
            } else if delim_depth > 0 {
                // Inside a multiline container, check if next non-blank line closes it.
                let next_closes = parsed[i + 1..]
                    .iter()
                    .find(|(_, t, _)| !t.is_empty())
                    .is_some_and(|(_, _, nt)| {
                        nt.iter()
                            .find(|t| t.kind != TokKind::Comment)
                            .is_some_and(|t| matches!(t.text.as_str(), ")" | "]" | "}"))
                    });
                if next_closes {
                    let top = frames.last().unwrap();
                    if orig <= top.orig_indent {
                        top.owner_canon
                    } else {
                        top.canon_indent
                    }
                } else {
                    frames.last().unwrap().canon_indent
                }
            } else {
                // Match the enclosing frame at or below `orig`.
                let mut idx = frames.len() - 1;
                while idx > 0 && orig < frames[idx].orig_indent {
                    idx -= 1;
                }
                frames[idx].canon_indent
            };
            out.push(format!("{}{}", " ".repeat(canon), trimmed));
            continue;
        }

        // Count leading closing delimiters on this line (e.g. `}`, `],`, `])`).
        let mut leading_closes = 0usize;
        for t in &code_tokens {
            if matches!(t.text.as_str(), ")" | "]" | "}") {
                leading_closes += 1;
            } else {
                break;
            }
        }

        let canon = if leading_closes > 0 && delim_depth > 0 {
            let target_depth = delim_depth.saturating_sub(leading_closes);
            // Pop any suites/continuations and closed delimiter frames down to target_depth.
            let mut owner = 0usize;
            while frames.len() > 1 && frames.last().unwrap().delim_depth > target_depth {
                let popped = frames.pop().unwrap();
                if popped.kind == FrameKind::Delim {
                    owner = popped.owner_canon;
                }
            }
            owner
        } else if prev_was_suite && orig > prev_code_orig {
            let new_canon = prev_code_canon + 2;
            frames.push(IndentFrame {
                orig_indent: orig,
                canon_indent: new_canon,
                owner_canon: prev_code_canon,
                delim_depth,
                kind: FrameKind::Suite,
            });
            new_canon
        } else if delim_depth > 0 && frames.last().unwrap().kind == FrameKind::Delim {
            frames.last().unwrap().canon_indent
        } else {
            // Normal line at current delimiter depth: pop frames deeper than `orig`.
            while frames.len() > 1 {
                let top = *frames.last().unwrap();
                if top.delim_depth != delim_depth {
                    break;
                }
                if top.kind == FrameKind::Delim {
                    break;
                }
                if orig < top.orig_indent {
                    frames.pop();
                } else {
                    break;
                }
            }
            let top = *frames.last().unwrap();
            if orig == top.orig_indent {
                top.canon_indent
            } else if orig > top.orig_indent {
                // Continuation line (e.g. `|>`, `| $Variant`, `then`, `else`, `->`, `where`, `or`).
                let base_canon = if top.kind == FrameKind::Continuation {
                    top.canon_indent
                } else {
                    top.canon_indent
                };
                let new_canon = base_canon + 2;
                frames.push(IndentFrame {
                    orig_indent: orig,
                    canon_indent: new_canon,
                    owner_canon: top.canon_indent,
                    delim_depth,
                    kind: FrameKind::Continuation,
                });
                new_canon
            } else {
                top.canon_indent
            }
        };

        out.push(format!("{}{}", " ".repeat(canon), trimmed));

        // Update delimiter depth after processing this line.
        let mut cur_depth = delim_depth;
        for t in &code_tokens {
            match t.text.as_str() {
                "(" | "[" | "{" => {
                    cur_depth += 1;
                    if cur_depth > delim_depth {
                        frames.push(IndentFrame {
                            orig_indent: orig,
                            canon_indent: canon + 2,
                            owner_canon: canon,
                            delim_depth: cur_depth,
                            kind: FrameKind::Delim,
                        });
                    }
                }
                ")" | "]" | "}" => {
                    if cur_depth > 0 {
                        cur_depth -= 1;
                        while frames.len() > 1 && frames.last().unwrap().delim_depth > cur_depth {
                            frames.pop();
                        }
                    }
                }
                _ => {}
            }
        }
        delim_depth = cur_depth;

        // Determine if this code line opens a suite for the next code line.
        let next_first_tok = parsed[i + 1..]
            .iter()
            .filter_map(|(_, _, nt)| nt.iter().find(|t| t.kind != TokKind::Comment))
            .next()
            .map(|t| t.text.as_str());
        prev_was_suite = line_ends_with_suite_opener(&code_tokens, next_first_tok);
        prev_code_orig = orig;
        prev_code_canon = canon;
    }

    out
}

fn has_balanced_delims(tokens: &[&Token]) -> bool {
    let mut depth = 0i32;
    for t in tokens {
        match t.text.as_str() {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => {
                depth -= 1;
                if depth < 0 {
                    return false;
                }
            }
            _ => {}
        }
    }
    depth == 0
}

fn find_top_level_tokens(tokens: &[&Token], needle: &str) -> Vec<usize> {
    let mut out = Vec::new();
    let mut depth = 0i32;
    for (i, t) in tokens.iter().enumerate() {
        match t.text.as_str() {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => depth -= 1,
            s if depth == 0 && s == needle => out.push(i),
            _ => {}
        }
    }
    out
}

fn slice_tokens_text(tokens: &[&Token], start: usize, end: usize) -> String {
    if start >= end || start >= tokens.len() {
        return String::new();
    }
    let slice: Vec<Token> = tokens[start..end.min(tokens.len())]
        .iter()
        .map(|t| (*t).clone())
        .collect();
    format_tokens_spacing(&slice)
}

fn is_func_header_tokens(code: &[&Token]) -> bool {
    let mut i = 0usize;
    if i + 1 < code.len() && code[i].text == "#" && matches!(code[i + 1].text.as_str(), "kernel" | "process") {
        i += 2;
    }
    while i < code.len()
        && matches!(
            code[i].text.as_str(),
            "pub" | "comptime"
        )
    {
        i += 1;
    }
    matches!(code.get(i).map(|t| t.text.as_str()), Some("func" | "io"))
}

fn is_data_type_header(code: &[&Token]) -> bool {
    let mut i = 0usize;
    while i < code.len() && matches!(code[i].text.as_str(), "pub") {
        i += 1;
    }
    if code.get(i).map(|t| t.text.as_str()) != Some("type") {
        return false;
    }
    let has_is_data = code
        .windows(2)
        .any(|w| w[0].text == "is" && w[1].text == "data");
    has_is_data && code.iter().any(|t| t.text == "=")
}

fn try_stack_data_type_line(indent: usize, code: &[&Token], line_len: usize) -> Option<Vec<String>> {
    if !is_data_type_header(code) {
        return None;
    }
    let eq_idx = code.iter().position(|t| t.text == "=")?;
    if eq_idx + 1 >= code.len() {
        return None;
    }
    let rhs = &code[eq_idx + 1..];
    let bars = find_top_level_tokens(rhs, "|");
    if bars.is_empty() || line_len <= MAX_LINE_WIDTH {
        return None;
    }
    let header = slice_tokens_text(code, 0, eq_idx + 1);
    let mut parts: Vec<String> = Vec::new();
    let mut prev = 0usize;
    for b in bars {
        let seg = slice_tokens_text(rhs, prev, b);
        if !seg.is_empty() {
            parts.push(seg);
        }
        prev = b + 1;
    }
    let tail = slice_tokens_text(rhs, prev, rhs.len());
    if !tail.is_empty() {
        parts.push(tail);
    }
    if parts.len() < 2 {
        return None;
    }
    let base = " ".repeat(indent);
    let inner = " ".repeat(indent + 2);
    let mut res = vec![format!("{base}{header}")];
    for p in parts {
        res.push(format!("{inner}| {p}"));
    }
    Some(res)
}

fn try_stack_pipe_line(indent: usize, code: &[&Token], line_len: usize) -> Option<Vec<String>> {
    if !has_balanced_delims(code) {
        return None;
    }
    if line_ends_with_suite_opener(code, None) {
        return None;
    }
    let pipes = find_top_level_tokens(code, "|>");
    // Require pipes to be infix (not already a leading `|> stage` continuation line).
    if pipes.is_empty() || pipes[0] == 0 {
        return None;
    }
    if pipes.len() < 2 && line_len <= MAX_LINE_WIDTH {
        return None;
    }
    let base = " ".repeat(indent);
    let inner = " ".repeat(indent + 2);
    let mut res = Vec::with_capacity(pipes.len() + 1);
    let head = slice_tokens_text(code, 0, pipes[0]);
    res.push(format!("{base}{head}"));
    for (pi, &pipe_pos) in pipes.iter().enumerate() {
        let end = pipes.get(pi + 1).copied().unwrap_or(code.len());
        let stage = slice_tokens_text(code, pipe_pos + 1, end);
        res.push(format!("{inner}|> {stage}"));
    }
    Some(res)
}

fn try_stack_if_then_else_line(
    indent: usize,
    code: &[&Token],
    line_len: usize,
) -> Option<Vec<String>> {
    if line_len <= MAX_LINE_WIDTH || !has_balanced_delims(code) {
        return None;
    }
    if line_ends_with_suite_opener(code, None) {
        return None;
    }
    let if_positions = find_top_level_tokens(code, "if");
    let then_positions = find_top_level_tokens(code, "then");
    let else_positions = find_top_level_tokens(code, "else");
    if if_positions.is_empty() || then_positions.is_empty() || else_positions.is_empty() {
        return None;
    }
    if then_positions.len() != else_positions.len() {
        return None;
    }
    // Collect break points at top-level `then` and `else` (keeping `else if ...` together).
    let mut breaks: Vec<usize> = Vec::new();
    let mut depth = 0i32;
    for (idx, t) in code.iter().enumerate() {
        match t.text.as_str() {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => depth -= 1,
            "then" | "else" if depth == 0 && idx > 0 => breaks.push(idx),
            _ => {}
        }
    }
    if breaks.len() < 2 {
        return None;
    }
    let base = " ".repeat(indent);
    let inner = " ".repeat(indent + 2);
    let mut res = Vec::with_capacity(breaks.len() + 1);
    res.push(format!("{base}{}", slice_tokens_text(code, 0, breaks[0])));
    for (bi, &pos) in breaks.iter().enumerate() {
        let end = breaks.get(bi + 1).copied().unwrap_or(code.len());
        res.push(format!("{inner}{}", slice_tokens_text(code, pos, end)));
    }
    Some(res)
}

fn try_stack_container_line(indent: usize, code: &[&Token], line_len: usize) -> Option<Vec<String>> {
    if line_len <= MAX_LINE_WIDTH || !has_balanced_delims(code) {
        return None;
    }
    if line_ends_with_suite_opener(code, None) {
        return None;
    }
    // Find a top-level (depth 0 -> 1) `{ ... }` or storage/array `[ ... ]` with 2+ items.
    let mut depth = 0i32;
    let mut best: Option<(usize, usize, Vec<usize>)> = None;
    let mut i = 0usize;
    while i < code.len() {
        let txt = code[i].text.as_str();
        if depth == 0 && matches!(txt, "{" | "[") {
            let close_ch = if txt == "{" { "}" } else { "]" };
            // For `[`, only stack collection/array literals (`#[`, `%[`, `~[`, `&[`, or bare `[`).
            let is_index_access = txt == "["
                && i > 0
                && code[i - 1].end == code[i].start
                && !matches!(code[i - 1].text.as_str(), "#" | "%" | "~" | "&");
            let mut inner_depth = 1i32;
            let mut commas = Vec::new();
            let mut has_pipe_or_semi = false;
            let mut j = i + 1;
            let mut close_idx = None;
            while j < code.len() {
                match code[j].text.as_str() {
                    "(" | "[" | "{" => inner_depth += 1,
                    ")" | "]" | "}" => {
                        inner_depth -= 1;
                        if inner_depth == 0 {
                            if code[j].text == close_ch {
                                close_idx = Some(j);
                            }
                            break;
                        }
                    }
                    "," if inner_depth == 1 => commas.push(j),
                    "|" | ";" if inner_depth == 1 => has_pipe_or_semi = true,
                    _ => {}
                }
                j += 1;
            }
            if let Some(end_idx) = close_idx {
                if !is_index_access && !has_pipe_or_semi && !commas.is_empty() {
                    // Prefer the largest span container on the line.
                    let span_len = end_idx - i;
                    if best.as_ref().is_none_or(|(bi, be, _)| span_len > be - bi) {
                        best = Some((i, end_idx, commas));
                    }
                }
                i = end_idx + 1;
                continue;
            }
        }
        match txt {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => depth -= 1,
            _ => {}
        }
        i += 1;
    }

    let (open_idx, close_idx, commas) = best?;
    // Extract comma-separated items inside open_idx..close_idx.
    let mut items: Vec<String> = Vec::new();
    let mut prev = open_idx + 1;
    for c in commas {
        let seg = slice_tokens_text(code, prev, c);
        if !seg.is_empty() {
            items.push(seg);
        }
        prev = c + 1;
    }
    let last = slice_tokens_text(code, prev, close_idx);
    if !last.is_empty() {
        items.push(last);
    }
    if items.len() < 2 {
        return None;
    }

    let base = " ".repeat(indent);
    let inner = " ".repeat(indent + 2);
    let prefix = slice_tokens_text(code, 0, open_idx + 1);
    let suffix = slice_tokens_text(code, close_idx, code.len());
    let mut res = Vec::with_capacity(items.len() + 2);
    res.push(format!("{base}{prefix}"));
    for item in items {
        res.push(format!("{inner}{item},"));
    }
    res.push(format!("{base}{suffix}"));
    Some(res)
}

/// Normalize already-multiline `{ ... }` and `#[...]` containers so opening
/// delimiters end their line, each item is on its own line, and closing
/// delimiters start their own line.
fn normalize_multiline_containers(lines: Vec<String>) -> Vec<String> {
    let mut out: Vec<String> = Vec::with_capacity(lines.len());
    let mut lines = lines.into_iter();
    while let Some(line) = lines.next() {
        if line.trim().is_empty() {
            out.push(line);
            continue;
        }
        let indent = count_leading_spaces(&line);
        let trimmed = line.trim();
        let toks = lex_line(trimmed);
        if toks.iter().any(|t| t.kind == TokKind::Comment) {
            out.push(line);
            continue;
        }
        let code: Vec<&Token> = toks.iter().collect();
        // Check if this line has an unclosed `{` or `[` with trailing tokens on the same line.
        let mut stack: Vec<(usize, &str)> = Vec::new();
        for (idx, t) in code.iter().enumerate() {
            match t.text.as_str() {
                "(" | "[" | "{" => stack.push((idx, t.text.as_str())),
                ")" | "]" | "}" => {
                    stack.pop();
                }
                _ => {}
            }
        }
        if let Some(&(open_idx, open_ch)) = stack.last()
            && matches!(open_ch, "{" | "[")
            && open_idx + 1 < code.len()
        {
            // Split right after the unclosed `{` or `[`.
            let prefix = slice_tokens_text(&code, 0, open_idx + 1);
            let rest = slice_tokens_text(&code, open_idx + 1, code.len());
            if !rest.is_empty() {
                out.push(format!("{}{}", " ".repeat(indent), prefix));
                out.push(format!("{}{}", " ".repeat(indent + 2), rest));
                // Moving a suite header inside the container also moves its body.
                if line_ends_with_suite_opener(&code[open_idx + 1..], None) {
                    shift_body_continuations(lines.as_mut_slice(), 0, indent, "  ", false);
                }
                continue;
            }
        }
        // Check if this line closes an earlier `{` or `[` after some item tokens on the same line.
        let mut depth = 0i32;
        let mut first_unmatched_close: Option<usize> = None;
        for (idx, t) in code.iter().enumerate() {
            match t.text.as_str() {
                "(" | "[" | "{" => depth += 1,
                ")" | "]" | "}" => {
                    if depth == 0 {
                        if matches!(t.text.as_str(), "}" | "]") {
                            first_unmatched_close = Some(idx);
                        }
                        break;
                    }
                    depth -= 1;
                }
                _ => {}
            }
        }
        if let Some(close_idx) = first_unmatched_close
            && close_idx > 0
        {
            let before = slice_tokens_text(&code, 0, close_idx);
            let after = slice_tokens_text(&code, close_idx, code.len());
            if !before.is_empty() && !after.is_empty() {
                let close_indent = indent.saturating_sub(2);
                out.push(format!("{}{}", " ".repeat(indent), before));
                out.push(format!("{}{}", " ".repeat(close_indent), after));
                continue;
            }
        }
        out.push(line);
    }
    out
}

fn shift_body_continuations(
    lines: &mut [String],
    start: usize,
    indent: usize,
    shift_prefix: &str,
    body_ends_with_return: bool,
) {
    let mut k = start;
    // If the split body ends with `return` and the very next non-blank line sits
    // at the same column `indent` (chained same-column `=> return` lambdas), that
    // line is the returned expression and must now be indented strictly deeper
    // than the newly opened `=>` suite (`shift_prefix + "  "`).
    let mut active_prefix = shift_prefix.to_string();
    let mut pending_same_indent_return = body_ends_with_return;
    while k < lines.len() {
        if lines[k].trim().is_empty() {
            k += 1;
            continue;
        }
        let sp = count_leading_spaces(&lines[k]);
        if sp > indent {
            pending_same_indent_return = false;
            lines[k] = format!("{active_prefix}{}", lines[k]);
            k += 1;
        } else if sp == indent && pending_same_indent_return {
            if active_prefix.len() == shift_prefix.len() {
                active_prefix.push_str("  ");
            }
            let toks = lex_line(lines[k].trim());
            let ends_return = toks
                .iter()
                .rev()
                .find(|t| t.kind != TokKind::Comment)
                .is_some_and(|t| t.text == "return");
            lines[k] = format!("{active_prefix}{}", lines[k]);
            pending_same_indent_return = ends_return;
            k += 1;
        } else {
            break;
        }
    }
}

/// Stack long lines (`> MAX_LINE_WIDTH`), pipe chains, data variants,
/// curried `func`/`io` signatures, long `if ... then ... else ...` expressions,
/// and records/arrays.
fn apply_vertical_stacking(orig_lines: Vec<String>) -> (Vec<String>, bool) {
    let mut lines = normalize_multiline_containers(orig_lines.clone());
    let mut changed = lines != orig_lines;
    let mut out: Vec<String> = Vec::with_capacity(lines.len());
    let mut i = 0usize;

    while i < lines.len() {
        let line = &lines[i];
        if line.trim().is_empty() {
            out.push(String::new());
            i += 1;
            continue;
        }
        let indent = count_leading_spaces(line);
        let trimmed = line.trim();
        let toks = lex_line(trimmed);
        let has_comment = toks.iter().any(|t| t.kind == TokKind::Comment);
        let code: Vec<&Token> = toks
            .iter()
            .filter(|t| t.kind != TokKind::Comment)
            .collect();

        if code.is_empty() || has_comment {
            out.push(line.clone());
            i += 1;
            continue;
        }

        // 1. Multiline `type ... is data = $A\n  | $B` normalization: put first variant on next line.
        if is_data_type_header(&code) {
            if let Some(eq_idx) = code.iter().position(|t| t.text == "=")
                && eq_idx + 1 < code.len()
            {
                let next_non_blank = lines[i + 1..]
                    .iter()
                    .find(|l| !l.trim().is_empty())
                    .map(|l| l.trim());
                if next_non_blank.is_some_and(|l| l.starts_with('|')) {
                    let header = slice_tokens_text(&code, 0, eq_idx + 1);
                    let first_variant = slice_tokens_text(&code, eq_idx + 1, code.len());
                    let base = " ".repeat(indent);
                    let inner = " ".repeat(indent + 2);
                    out.push(format!("{base}{header}"));
                    out.push(format!("{inner}| {first_variant}"));
                    changed = true;
                    i += 1;
                    continue;
                }
            }
            if let Some(stacked) = try_stack_data_type_line(indent, &code, line.len()) {
                out.extend(stacked);
                changed = true;
                i += 1;
                continue;
            }
        }

        // 2. Long curried `func` / `io` signatures.
        if is_func_header_tokens(&code) && line.len() > MAX_LINE_WIDTH && has_balanced_delims(&code) {
            let arrows = find_top_level_tokens(&code, "=>");
            if let Some(&fat_arrow) = arrows.first() {
                let base = " ".repeat(indent);
                let inner = " ".repeat(indent + 2);
                let has_inline_body = fat_arrow + 1 < code.len();
                let header_tokens = &code[..=fat_arrow];
                let header_text = slice_tokens_text(header_tokens, 0, header_tokens.len());
                let body_text = if has_inline_body {
                    Some(slice_tokens_text(&code, fat_arrow + 1, code.len()))
                } else {
                    None
                };
                // Keeping `do`, `produce` and bare `return` attached to `=>` preserves
                // Squid's expression-body and curried `own`-parameter lowering semantics:
                // splitting `=> do try:` into a suite turns the return type into `Unit`,
                // and splitting `=> return` into a suite breaks curried `own` flattening.
                let keep_body_on_arrow = has_inline_body
                    && ((matches!(code[fat_arrow + 1].text.as_str(), "do" | "produce")
                        && code.last().is_some_and(|t| t.text == ":"))
                        || (code.len() == fat_arrow + 2 && code[fat_arrow + 1].text == "return"));

                // First try just moving the inline body onto the next line.
                if let Some(body) = &body_text
                    && !keep_body_on_arrow
                    && indent + header_text.len() <= MAX_LINE_WIDTH
                {
                    let body_ends_return = code[fat_arrow + 1..]
                        .last()
                        .is_some_and(|t| t.text == "return");
                    out.push(format!("{base}{header_text}"));
                    out.push(format!("{inner}{body}"));
                    shift_body_continuations(&mut lines, i + 1, indent, "  ", body_ends_return);
                    changed = true;
                    i += 1;
                    continue;
                }

                // Header itself exceeds MAX_LINE_WIDTH: stack `->` params and/or `where { ... }`.
                let where_positions = find_top_level_tokens(header_tokens, "where");
                let where_idx = where_positions.first().copied();
                let sig_end = where_idx.unwrap_or(fat_arrow);
                let arrow_params = find_top_level_tokens(&header_tokens[..sig_end], "->");

                let mut header_lines: Vec<String> = Vec::new();
                if let Some(w_idx) = where_idx {
                    let sig_text = slice_tokens_text(header_tokens, 0, w_idx);
                    if !arrow_params.is_empty() && indent + sig_text.len() > MAX_LINE_WIDTH {
                        header_lines.push(format!(
                            "{base}{}",
                            slice_tokens_text(header_tokens, 0, arrow_params[0])
                        ));
                        for (ai, &apos) in arrow_params.iter().enumerate() {
                            let aend = arrow_params.get(ai + 1).copied().unwrap_or(w_idx);
                            header_lines.push(format!(
                                "{inner}{}",
                                slice_tokens_text(header_tokens, apos, aend)
                            ));
                        }
                    } else {
                        header_lines.push(format!("{base}{sig_text}"));
                    }
                    header_lines.push(format!(
                        "{inner}{}",
                        slice_tokens_text(header_tokens, w_idx, header_tokens.len())
                    ));
                } else if !arrow_params.is_empty() {
                    header_lines.push(format!(
                        "{base}{}",
                        slice_tokens_text(header_tokens, 0, arrow_params[0])
                    ));
                    for (ai, &apos) in arrow_params.iter().enumerate() {
                        let aend = arrow_params
                            .get(ai + 1)
                            .copied()
                            .unwrap_or(header_tokens.len());
                        header_lines.push(format!(
                            "{inner}{}",
                            slice_tokens_text(header_tokens, apos, aend)
                        ));
                    }
                }

                if header_lines.len() >= 2 {
                    if keep_body_on_arrow
                        && let Some(body) = body_text
                    {
                        if let Some(last_hdr) = header_lines.last_mut() {
                            last_hdr.push(' ');
                            last_hdr.push_str(&body);
                        }
                        out.extend(header_lines);
                        shift_body_continuations(&mut lines, i + 1, indent, "  ", false);
                    } else {
                        out.extend(header_lines);
                        if let Some(body) = body_text {
                            // Body must be indented strictly deeper than the `=>` continuation line (`indent + 2`).
                            let body_ends_return = code[fat_arrow + 1..]
                                .last()
                                .is_some_and(|t| t.text == "return");
                            out.push(format!("{}{}", " ".repeat(indent + 4), body));
                            shift_body_continuations(
                                &mut lines,
                                i + 1,
                                indent,
                                "    ",
                                body_ends_return,
                            );
                        } else {
                            // Shift the existing suite body right after this header by +2 so `lexer.goose` sees valid suite indent.
                            shift_body_continuations(&mut lines, i + 1, indent, "  ", false);
                        }
                    }
                    changed = true;
                    i += 1;
                    continue;
                } else if let Some(body) = body_text
                    && !keep_body_on_arrow
                {
                    let body_ends_return = code[fat_arrow + 1..]
                        .last()
                        .is_some_and(|t| t.text == "return");
                    out.push(format!("{base}{header_text}"));
                    out.push(format!("{inner}{body}"));
                    shift_body_continuations(&mut lines, i + 1, indent, "  ", body_ends_return);
                    changed = true;
                    i += 1;
                    continue;
                }
            }
        }

        // 3. Pipe chains `|>`.
        if let Some(stacked) = try_stack_pipe_line(indent, &code, line.len()) {
            out.extend(stacked);
            changed = true;
            i += 1;
            continue;
        }

        // 4. Long `if ... then ... else ...` expressions.
        if let Some(stacked) = try_stack_if_then_else_line(indent, &code, line.len()) {
            out.extend(stacked);
            changed = true;
            i += 1;
            continue;
        }

        // 5. Long single-line records `{ ... }` and storage/array literals `#[...]`.
        if let Some(stacked) = try_stack_container_line(indent, &code, line.len()) {
            out.extend(stacked);
            changed = true;
            i += 1;
            continue;
        }

        out.push(line.clone());
        i += 1;
    }

    (out, changed)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum TopKind {
    ModuleDoc,
    Import,
    Export,
    Decl,
    CommentOnly,
}

fn classify_top_line(line: &str) -> TopKind {
    let trimmed = line.trim();
    if trimmed.starts_with("//!") {
        return TopKind::ModuleDoc;
    }
    if trimmed.starts_with("//") {
        return TopKind::CommentOnly;
    }
    let toks = lex_line(trimmed);
    let mut head = 0usize;
    while head < toks.len()
        && matches!(
            toks[head].text.as_str(),
            "pub" | "comptime"
        )
    {
        head += 1;
    }
    match toks.get(head).map(|t| t.text.as_str()) {
        Some("import") => TopKind::Import,
        Some("export") => TopKind::Export,
        _ => TopKind::Decl,
    }
}

fn line_opens_block_or_container(line: &str) -> bool {
    let toks = lex_line(line.trim());
    let Some(last) = toks.iter().rev().find(|t| t.kind != TokKind::Comment) else {
        return false;
    };
    matches!(last.text.as_str(), ":" | "of" | "=>" | "{" | "[" | "(")
}

fn line_starts_closing_or_else(line: &str) -> bool {
    let toks = lex_line(line.trim());
    let Some(first) = toks.iter().find(|t| t.kind != TokKind::Comment) else {
        return false;
    };
    matches!(first.text.as_str(), "}" | "]" | ")" | "else")
}

fn is_attribute_line(line: &str) -> bool {
    let line = line.trim();
    if !line.starts_with("@[") {
        return false;
    }
    lex_line(line)
        .iter()
        .rev()
        .find(|token| token.kind != TokKind::Comment)
        .is_some_and(|token| token.text == "]")
}

/// Apply opinionated blank-line rhythm:
/// - No leading/trailing blank lines; collapse 2+ blank lines to 1.
/// - No blank lines right after block/container openers (`:`, `of`, `=>`, `{`, `[`, `(`)
///   or right before closing delimiters / `else:` / between `@[attr]` and its declaration.
/// - Group consecutive `import`s and `export`s together with 1 blank line separating them
///   from declarations; always separate multi-line top-level declarations with 1 blank line
///   while keeping consecutive single-line declarations compact if written together.
fn normalize_blank_lines(lines: Vec<String>) -> Vec<String> {
    // First pass: trim leading/trailing blanks, collapse runs, strip blanks after openers / before closers / after @[attr].
    let mut cleaned: Vec<String> = Vec::with_capacity(lines.len());
    for (idx, line) in lines.iter().enumerate() {
        if line.trim().is_empty() {
            if cleaned.is_empty() || cleaned.last().is_some_and(|l| l.is_empty()) {
                continue;
            }
            let prev = cleaned.last().unwrap();
            if line_opens_block_or_container(prev) || is_attribute_line(prev) {
                continue;
            }
            let next_non_blank = lines[idx + 1..].iter().find(|l| !l.trim().is_empty());
            if let Some(next) = next_non_blank
                && line_starts_closing_or_else(next)
            {
                continue;
            }
            cleaned.push(String::new());
        } else {
            cleaned.push(line.clone());
        }
    }
    while cleaned.last().is_some_and(|l| l.is_empty()) {
        cleaned.pop();
    }

    // Second pass: group top-level items (indent == 0) and enforce canonical vertical spacing.
    struct TopItem {
        lines: Vec<String>,
        kind: TopKind,
        is_multiline: bool,
        had_blank_before: bool,
    }

    let mut items: Vec<TopItem> = Vec::new();
    let mut i = 0usize;
    let mut saw_blank = false;

    while i < cleaned.len() {
        if cleaned[i].is_empty() {
            saw_blank = true;
            i += 1;
            continue;
        }
        let had_blank_before = saw_blank;
        saw_blank = false;

        // Module doc block (`//! ...`).
        if cleaned[i].starts_with("//!") {
            let mut block = Vec::new();
            while i < cleaned.len() && cleaned[i].starts_with("//!") {
                block.push(cleaned[i].clone());
                i += 1;
            }
            items.push(TopItem {
                is_multiline: block.len() > 1,
                lines: block,
                kind: TopKind::ModuleDoc,
                had_blank_before,
            });
            continue;
        }

        // Collect attached leading `//` comments and `@[...]` attributes at indent 0.
        let mut block: Vec<String> = Vec::new();
        while i < cleaned.len()
            && !cleaned[i].is_empty()
            && count_leading_spaces(&cleaned[i]) == 0
            && (cleaned[i].starts_with("//") || is_attribute_line(&cleaned[i]))
            && !cleaned[i].starts_with("//!")
        {
            block.push(cleaned[i].clone());
            i += 1;
        }

        // If the comments were followed by a blank line or EOF, emit as standalone comment block.
        if i >= cleaned.len() || cleaned[i].is_empty() {
            items.push(TopItem {
                is_multiline: block.len() > 1,
                lines: block,
                kind: TopKind::CommentOnly,
                had_blank_before,
            });
            continue;
        }

        // Collect the top-level declaration line and all of its indented body lines
        // (including internal blank lines and closing delimiter lines at indent 0).
        let decl_start_idx = block.len();
        let kind = classify_top_line(&cleaned[i]);
        let mut decl_code_lines = 0usize;
        let mut delim_depth = 0i32;

        loop {
            let line = &cleaned[i];
            block.push(line.clone());
            if !line.trim().is_empty() {
                decl_code_lines += 1;
                for t in lex_line(line.trim()) {
                    if t.kind == TokKind::Comment {
                        continue;
                    }
                    match t.text.as_str() {
                        "(" | "[" | "{" => delim_depth += 1,
                        ")" | "]" | "}" => delim_depth -= 1,
                        _ => {}
                    }
                }
            }
            i += 1;
            if i >= cleaned.len() {
                break;
            }
            if delim_depth > 0 {
                continue;
            }
            // Look ahead past any blank lines to see if the next non-blank line belongs to this item.
            if cleaned[i].is_empty() {
                let next_nb = cleaned[i + 1..].iter().find(|l| !l.is_empty());
                if let Some(next) = next_nb
                    && count_leading_spaces(next) > 0
                {
                    continue;
                }
                break;
            }
            if count_leading_spaces(&cleaned[i]) > 0 {
                continue;
            }
            // Also keep `else:` at indent 0 attached if any.
            if cleaned[i].starts_with("else") {
                continue;
            }
            break;
        }

        // Trim any trailing blank lines accidentally pulled inside a block.
        while block.last().is_some_and(|l| l.is_empty()) {
            block.pop();
        }
        let has_attrs = block[..decl_start_idx]
            .iter()
            .any(|l| is_attribute_line(l));
        items.push(TopItem {
            is_multiline: decl_code_lines > 1 || has_attrs,
            lines: block,
            kind,
            had_blank_before,
        });
    }

    let mut result: Vec<String> = Vec::with_capacity(cleaned.len() + items.len());
    for (idx, item) in items.iter().enumerate() {
        if idx > 0 {
            let prev = &items[idx - 1];
            let blank = match (prev.kind, item.kind) {
                (TopKind::ModuleDoc, _) => true,
                (TopKind::Import, TopKind::Import) => false,
                (TopKind::Import, _) => true,
                (_, TopKind::Import) => true,
                (TopKind::Export, TopKind::Export) => false,
                (TopKind::Export, _) => true,
                (_, TopKind::Export) => true,
                _ => prev.is_multiline || item.is_multiline || item.had_blank_before,
            };
            if blank {
                result.push(String::new());
            }
        }
        result.extend(item.lines.iter().cloned());
    }

    result
}

/// Put declaration attributes on their own lines before the declaration.
fn split_declaration_attributes(source: &str) -> Vec<String> {
    let mut lines = Vec::new();
    let mut depth = 0usize;
    let mut declaration_indent = 0;
    let mut leading_pub = false;
    for line in source.split('\n') {
        let tokens = lex_line(line);
        let mut next = 0;
        if depth == 0 && !leading_pub {
            declaration_indent = count_leading_spaces(line);
            if tokens.first().is_some_and(|t| t.text == "pub")
                && tokens.get(1).is_some_and(|t| t.text == "@")
                && tokens.get(2).is_some_and(|t| t.text == "[")
            {
                leading_pub = true;
                next = 1;
            }
        }
        let mut remainder = line;
        loop {
            let at_attribute = tokens.get(next).is_some_and(|t| t.text == "@")
                && tokens.get(next + 1).is_some_and(|t| t.text == "[");
            if depth == 0 && !at_attribute {
                if leading_pub && tokens.get(next).is_some_and(|t| t.kind != TokKind::Comment) {
                    lines.push(format!(
                        "{}pub {}",
                        " ".repeat(declaration_indent),
                        remainder.trim_start(),
                    ));
                    leading_pub = false;
                } else {
                    lines.push(remainder.to_string());
                }
                break;
            }
            let start = if depth == 0 {
                let start = tokens[next].start;
                next += 2;
                depth = 1;
                start
            } else {
                0
            };
            while next < tokens.len() && depth != 0 {
                match tokens[next].text.as_str() {
                    "[" => depth += 1,
                    "]" => depth -= 1,
                    _ => {}
                }
                next += 1;
            }
            let end = if depth == 0
                && tokens.get(next).is_some_and(|t| t.kind != TokKind::Comment)
            {
                tokens[next - 1].end
            } else {
                line.len()
            };
            if start == 0 {
                lines.push(line[..end].to_string());
            } else {
                lines.push(format!(
                    "{}{}",
                    " ".repeat(declaration_indent),
                    &line[start..end],
                ));
            }
            if end == line.len() {
                break;
            }
            remainder = &line[tokens[next].start..];
            if !(tokens[next].text == "@" && tokens.get(next + 1).is_some_and(|t| t.text == "[")) {
                let prefix = if leading_pub { "pub " } else { "" };
                lines.push(format!("{}{prefix}{remainder}", " ".repeat(declaration_indent)));
                leading_pub = false;
                break;
            }
        }
    }
    lines
}

fn format_lines_spacing_and_parens(raw_lines: &[String]) -> Vec<String> {
    let mut pass1_lines: Vec<String> = Vec::with_capacity(raw_lines.len());
    let mut non_expr_block_indent: Option<usize> = None;
    let mut in_func_header = false;

    for (line_idx, raw_line) in raw_lines.iter().enumerate() {
        let trimmed_end = raw_line.trim_end_matches([' ', '\t']);
        if trimmed_end.trim().is_empty() {
            pass1_lines.push(String::new());
            continue;
        }

        let indent_len = count_leading_spaces(trimmed_end);
        let indent = " ".repeat(indent_len);

        let mut tokens = lex_line(trimmed_end);
        if tokens.is_empty() {
            continue;
        }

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
                "pub" | "comptime"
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
                .map(String::as_str);
            let next_line_continues =
                next_non_blank.is_some_and(line_starts_with_continuation);
            tokens = normalize_line_parens(tokens, next_line_continues);
        }

        let formatted_body = format_tokens_spacing(&tokens);
        pass1_lines.push(format!("{indent}{formatted_body}"));
    }

    pass1_lines
}

/// Format a Squid source file with deterministic spacing, strict 2-space
/// indentation, vertical stacking, opinionated blank-line rhythm, LF endings,
/// normalized parentheses, and trailing newline, preserving comments and AST
/// structure.
pub fn format_source(source: &str) -> String {
    let normalized = source.replace("\r\n", "\n").replace('\r', "\n");
    let raw_lines = split_declaration_attributes(&normalized);
    let pass1_lines = format_lines_spacing_and_parens(&raw_lines);

    let mut current = normalize_indentation(pass1_lines);
    let mut any_stacked = false;
    for _ in 0..32 {
        let (stacked, stacked_changed) = apply_vertical_stacking(current);
        current = if stacked_changed {
            any_stacked = true;
            normalize_indentation(stacked)
        } else {
            stacked
        };
        if !stacked_changed {
            break;
        }
    }
    if any_stacked {
        // Re-run paren/spacing normalization on newly split lines so lines freed
        // from trailing unmatched delimiters stabilize in a single pass.
        current = normalize_indentation(format_lines_spacing_and_parens(&current));
    }
    let out_lines = normalize_blank_lines(current);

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
            "Usage: squid fmt [--check] [--stdout] [--stdin] <FILE.sq|DIR...>\n\n\
             Format Squid source files in place (or verify with --check, or read stdin with --stdin)."
        );
        return 0;
    }

    let mut check_only = false;
    let mut to_stdout = false;
    let mut from_stdin = false;
    let mut paths: Vec<String> = Vec::new();
    for arg in args {
        match arg.as_str() {
            "--check" => check_only = true,
            "--stdout" => to_stdout = true,
            "--stdin" | "-" => from_stdin = true,
            "-h" | "--help" => {
                println!("Usage: squid fmt [--check] [--stdout] [--stdin] <FILE.sq|DIR...>");
                return 0;
            }
            a if a.starts_with('-') => {
                eprintln!("Unknown option for `squid fmt`: {a}");
                return 2;
            }
            _ => paths.push(arg.clone()),
        }
    }

    if from_stdin {
        use std::io::Read;
        let mut src = String::new();
        if let Err(e) = std::io::stdin().read_to_string(&mut src) {
            eprintln!("Failed to read stdin: {e}");
            return 1;
        }
        let formatted = format_source(&src);
        if check_only {
            return if formatted == src { 0 } else { 1 };
        }
        print!("{formatted}");
        return 0;
    }

    if paths.is_empty() {
        eprintln!("Usage: squid fmt [--check] [--stdout] [--stdin] <FILE.sq|DIR...>");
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
    fn distinguishes_use_witnesses_from_binding_annotations() {
        let input = "func f () =>\n  use value:U32\n  use next:U32<-42\n";
        let expected = "func f () =>\n  use value :U32\n  use next: U32 <- 42\n";
        assert_eq!(format_source(input), expected);
        assert_eq!(format_source(expected), expected);
    }

    #[test]
    fn custom_operator_declaration_and_sections_round_trip() {
        let source = "func (++) (a: String) -> (b: String): String => a.concat b\nfunc dbl (x: String): String => x ++ x\n";
        assert_eq!(format_source(source), source);
    }

    #[test]
    fn keeps_functor_operator_attached() {
        let source = "func next value => increment<$>$Just value\n";
        assert_eq!(
            format_source(source),
            "func next value => increment <$> $Just value\n",
        );
    }

    #[test]
    fn keeps_string_pattern_prefix_attached() {
        let source = "func operand value => case value of\n  $\"*{n}\" => $\"got {n}\"\n  _ => f $ \"\"\n";
        assert_eq!(format_source(source), source);
    }

    #[test]
    fn preserves_operator_sections_and_composition() {
        let source = "func demo xs =>\n  let a = array.split_by (== ',') xs\n  let b = array.map ((+ 1) >>> (* 2)) xs\n  let c = array.map ((10 -) <<< (& 0xff)) xs\n  let d = F32.abs (-2.0)\n  let e = (&xs[0..1]).length\n  let f = (& 0xff)\n  return (a, b, c, d, e, f)\n";
        assert_eq!(format_source(source), source);
    }

    #[test]
    fn places_attributes_above_declarations() {
        let source = "pub @[inline] @[other] func answer () => 42\n@[tag] let value = 7\n";
        let expected = "@[inline]\n@[other]\npub func answer () => 42\n\n@[tag]\nlet value = 7\n";
        assert_eq!(format_source(source), expected);
        assert_eq!(format_source(expected), expected);
        let commented = "@[inline] // preserve this\npub func answer () => 42\n";
        assert_eq!(
            format_source(commented),
            "@[inline]  // preserve this\npub func answer () => 42\n",
        );
    }


    #[test]
    fn preserves_storage_and_constructors_and_backticks() {
        let src = "func f (xs: own #[U32])-> #[U32] =>\r\n  let y=xs[0]  +  -1\r\n  let z = x `add` y // comment\r\n  return $Just #[1,2,3]\r\n\r\n\r\n";
        let out = format_source(src);
        assert_eq!(
            out,
            "func f (xs: own #[U32]) -> #[U32] =>\n  let y = xs[0] + -1\n  let z = x `add` y  // comment\n  return $Just #[1, 2, 3]\n"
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
  if let $Just [first,... rest]=opt:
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
  if let $Just [first, ...rest] = opt:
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

    #[test]
    fn keeps_named_return_target_attached() {
        let src = "\
func f (x: U32) -> (xs: #[U32]) -> (pairs: #[#[U32]]): U32 =>
  for[outer] i in xs:
    for[inner] 0..i:
      continue[outer]
  for[ev] ever:
    break[ev]
  for[labeled_pat] [a, b] in pairs:
    let _ = a + b
  for[single] in pairs:
    let _ = single
  for [a, b] in pairs:
    let _ = a + b
  let _ = do:
    return[do]   $Nothing
  return[f]    @copy x
";
        let expected = "\
func f (x: U32) -> (xs: #[U32]) -> (pairs: #[#[U32]]): U32 =>
  for[outer] i in xs:
    for[inner] 0..i:
      continue[outer]
  for[ev] ever:
    break[ev]
  for[labeled_pat] [a, b] in pairs:
    let _ = a + b
  for [single] in pairs:
    let _ = single
  for [a, b] in pairs:
    let _ = a + b
  let _ = do:
    return[do] $Nothing
  return[f] @copy x
";
        assert_eq!(format_source(src), expected);
        assert_eq!(format_source(expected), expected);
    }

    #[test]
    fn normalizes_column_aligned_case_arms_to_two_space_indent() {
        let src = "\
import * as test from \"std/test\"

import { is_whitespace } from \"std/text\"
io solve (input: Text): U32 =>

  let c_count = 0
  let last_position = 6
  for c in input:
      if is_whitespace c:
          continue
      let position = case c of
                     'o' => 1
                     'y' => 2
                     _ => @panic \"invalid color\"
      c_count := self + 1
      last_position := min self position

  return (c_count - 1) * 6 + last_position
@[test.suite]

test \"rybryb\":
    use test.eq \"answer\" 32 (solve \"rybryb\")
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
import * as test from \"std/test\"
import { is_whitespace } from \"std/text\"

io solve (input: Text): U32 =>
  let c_count = 0
  let last_position = 6
  for c in input:
    if is_whitespace c:
      continue
    let position = case c of
      'o' => 1
      'y' => 2
      _ => @panic \"invalid color\"
    c_count := self + 1
    last_position := min self position

  return (c_count - 1) * 6 + last_position

@[test.suite]
test \"rybryb\":
  use test.eq \"answer\" 32 (solve \"rybryb\")
"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn stacks_pipe_chains_data_variants_and_if_expressions() {
        let src = "\
type Token is data = $Ident Text | $Number U64 | $String Text | $Symbol U32 | $Keyword Text | $Comment Text | $Eof
func run (input: Text) -> (flag: Bool) -> (other: Bool): U32 =>
  let total = input |> split_lines |> filter non_empty |> collect
  let chosen = if flag and total.length > 10 then total.length + 1000 else if other then total.length + 2000 else 0
  let short_pipe = input |> trim
  return chosen + short_pipe.length
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
type Token is data =
  | $Ident Text
  | $Number U64
  | $String Text
  | $Symbol U32
  | $Keyword Text
  | $Comment Text
  | $Eof

func run (input: Text) -> (flag: Bool) -> (other: Bool): U32 =>
  let total = input
    |> split_lines
    |> filter non_empty
    |> collect
  let chosen = if flag and total.length > 10
    then total.length + 1000
    else if other
    then total.length + 2000
    else 0
  let short_pipe = input |> trim
  return chosen + short_pipe.length
"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn stacks_long_records_arrays_and_curried_signatures() {
        let src = "\
func compute_weighted_average (first_samples: #[F64]) -> (second_samples: #[F64]) -> (scale_factor: F64): F64 where { Format F64 } =>
  let cfg = { host: \"localhost\", port: 8080, connect_timeout_ms: 5000, read_timeout_ms: 15000, retries: 3 }
  let xs = #[1000000, 2000000, 3000000, 4000000, 5000000, 6000000, 7000000, 8000000, 9000000, 10000000]
  return scale_factor
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
func compute_weighted_average (first_samples: #[F64])
  -> (second_samples: #[F64])
  -> (scale_factor: F64): F64
  where { Format F64 } =>
    let cfg = {
      host: \"localhost\",
      port: 8080,
      connect_timeout_ms: 5000,
      read_timeout_ms: 15000,
      retries: 3,
    }
    let xs = #[
      1000000,
      2000000,
      3000000,
      4000000,
      5000000,
      6000000,
      7000000,
      8000000,
      9000000,
      10000000,
    ]
    return scale_factor
"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn keeps_attached_borrow_arguments_distinct_from_bitwise_and() {
        let source = "let total = solve &input[..]\nlet mask = left & right\n";
        assert_eq!(format_source(source), source);
        assert_eq!(format_source("let mask = left&right\n"), "let mask = left & right\n");
    }

    #[test]
    fn keeps_ranges_borrow_slices_and_receive_tight() {
        let src = "\
type Byte = 0 ..= 255
type Lower = 'a' ..= 'z' | '0' ..= '9'
func slice_demo (source: Text) -> (ch: U32): (&[U32], Bool) =>
  let view = &source[0 .. source.length]
  let ok = case ch of
    -10 ..= -1 => false
    0 ..= 255 => true
    _ => false
  return (view, ok)
";
        let out = format_source(src);
        assert_eq!(
            out,
            "\
type Byte = 0..=255
type Lower = 'a'..='z' | '0'..='9'

func slice_demo (source: Text) -> (ch: U32): (&[U32], Bool) =>
  let view = &source[0..source.length]
  let ok = case ch of
    -10..= -1 => false
    0..=255 => true
    _ => false
  return (view, ok)
"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn formats_while_and_labeled_while_loops() {
        let src = "\
func count_down (n: U32): U32 =>
  let i = n
  while[outer] i > 0:
    if i == 3: break[outer]
    i := self - 1
  return i

func drain (xs: &[U32]): U32 =>
  let cur = xs
  let total = 0u32
  while[scan] let [head, ...tail] = cur:
    total := self + head
    cur := tail
  return total
";
        let out = format_source(src);
        assert_eq!(out, src);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn preserves_continuation_indent_when_splitting_curried_func_return() {
        let src = "\
pub func agent_in_fov (position_a: F32) -> (position_b: F32) -> (forward_x: F32) => func (target_x: F32) => return
  check_fov position_a position_b forward_x target_x
";
        let out = format_source(src);
        let return_indent = out
            .lines()
            .find(|l| l.trim().ends_with("return"))
            .map(super::count_leading_spaces)
            .expect("missing return line");
        let expr_indent = out
            .lines()
            .find(|l| l.trim().starts_with("check_fov"))
            .map(super::count_leading_spaces)
            .expect("missing continuation line");
        assert!(
            expr_indent > return_indent,
            "continuation expression must remain indented deeper than return:\n{out}"
        );
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn deeply_curried_func_and_trailing_record_brace_stabilize_in_one_pass() {
        let deep = "\
pub func wide (a: F32) => func (b: F32) => func (c: F32) => func (d: F32) => func (e: F32) => func (f: F32) => func (g: F32) => a + b + c + d + e + f + g
";
        let deep_out = format_source(deep);
        assert_eq!(
            format_source(&deep_out),
            deep_out,
            "deeply curried func should be idempotent in one pass:\n{deep_out}"
        );

        let rec = "\
func build (lane: U32) -> (limit: U32) -> (read_at: U32 -> F32) =>
  return $Check {passed: true,
    actual_low: if lane < limit then (read_at lane) else 0.0, actual_high: 0.0}
";
        let rec_out = format_source(rec);
        assert_eq!(
            format_source(&rec_out),
            rec_out,
            "multiline record with trailing brace should be idempotent in one pass:\n{rec_out}"
        );

        let chained_return = "\
pub func advance (program: Program [action, condition]) => func (state: State local) -> (destination_frames: own #[Frame]) -> (destination_visited: own #[U32]) => return
  func (seconds: F32) => func (budget: U32) => func (max_frames: U32) => return
  func (act: action -> Tick -> local -> Result local) => func (ready: condition -> local -> Bool) => return
  func (cleanup: U32 -> local -> local) : U32 =>
    return budget
";
        let chained_out = format_source(chained_return);
        let ready_indent = chained_out
            .lines()
            .find(|l| l.trim().starts_with("func (ready:"))
            .map(super::count_leading_spaces)
            .expect("missing ready line");
        let cleanup_indent = chained_out
            .lines()
            .find(|l| l.trim().starts_with("func (cleanup:"))
            .map(super::count_leading_spaces)
            .expect("missing cleanup line");
        assert!(
            cleanup_indent > ready_indent,
            "returned lambda must indent strictly deeper than enclosing suite `=> return`:\n{chained_out}"
        );
        assert_eq!(format_source(&chained_out), chained_out);

        let adjacent_return_fns = "\
pub func find_path (state: own Services) -> (columns: U32) -> (rows: U32) -> (blocked: #[F32]) -> (start: U32): U32 => return
  ask state columns rows blocked start
pub func find_path_only (state: own Services): U32 =>
  return 0
";
        let adj_out = format_source(adjacent_return_fns);
        let second_fn_indent = adj_out
            .lines()
            .find(|l| l.trim().starts_with("pub func find_path_only"))
            .map(super::count_leading_spaces)
            .expect("missing second func");
        assert_eq!(
            second_fn_indent, 0,
            "following top-level func must stay at column 0:\n{adj_out}"
        );
        assert_eq!(format_source(&adj_out), adj_out);

        let do_try_fn = "\
pub func read_field (words: &[U32]) -> (cursor: U32) -> (expected_id: U32): Maybe (a, U32) where { Codec a } => do try:
  use value <- words.get cursor
  return $Just (value, cursor + 1)
";
        let do_try_out = format_source(do_try_fn);
        assert!(
            do_try_out.contains("where { Codec a } => do try:\n"),
            "`=> do try:` must stay attached to `=>` so expression body is preserved:\n{do_try_out}"
        );
        assert_eq!(format_source(&do_try_out), do_try_out);

        let producer = "\
func values_between_boundaries (initial_value: U32) -> (final_value: U32) => produce[out] iter.stream:
  yield[out] initial_value
  yield final_value
";
        let formatted = format_source(producer);
        assert!(formatted.contains("=> produce[out] iter.stream:\n"), "{formatted}");
        assert_eq!(format_source(&formatted), formatted);

        let curried_own_return = "\
pub func restore_into (destination: own #[Frame]) -> (program: Program [action, condition]) -> (max_frames: U32) => return
  func (words: #[U32]): #[Frame] =>
    return destination
";
        let own_ret_out = format_source(curried_own_return);
        assert!(
            own_ret_out.contains("-> (max_frames: U32) => return\n"),
            "bare `=> return` must stay attached to `=>` to preserve curried `own` flattening:\n{own_ret_out}"
        );
        assert_eq!(format_source(&own_ret_out), own_ret_out);
    }

    #[test]
    fn formats_labeled_loops_targeted_jumps_else_if_and_exclusive_ranges() {
        let src = "\
func demo (xs: &[U8]) -> (n: U32) -> (opt: Maybe U32) -> (pairs: #[(U32, U32)]): U32 =>
  let mut_i: 0..4096 = 0
  let arr: #[256; 0..=255] = #[256; 0]
  let res = do:
    for[outer] i in 0..<n:
      while[scan] mut_i < n:
        if xs[mut_i] == 0: continue[scan]
        else if xs[mut_i] == 1: break[outer]
        else let $Just v = opt: return[do] v
        else: return[demo] i
    for[inf] ever:
      break[inf]
    for [a, b] in pairs:
      mut_i := a + b
    return[do] arr[0]
  return res
";
        let out = format_source(src);
        assert_eq!(out, src);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn formats_conditional_suites_and_preserves_expression_fallbacks() {
        let source = "func choose x =>\n  if x < 0: return 0\n  else if x > 2: // clamp\n    return 2\n  else: return x\n";
        let formatted = format_source(source);
        assert!(formatted.contains("else if x > 2:  // clamp"));
        assert_eq!(format_source(&formatted), formatted);
        let expr = "func fallback x => return if x then { a: 1 }\n  else { a: 2 }\n";
        assert!(!format_source(expr).contains("else if"));
        let view = "func cut xs => (&xs[..2], &xs[2..])\n";
        assert_eq!(format_source(view), view);
    }

    #[test]
    fn preserves_expression_else_before_the_next_record_field() {
        let source = "\
func bounds items -> left -> front =>
  return {
    left: if items == 0
    then 0.0
    else left, front: if items == 0
    then 0.0
    else front,
  }
";
        assert_eq!(format_source(source), source);
    }

    #[test]
    fn indents_case_arms_when_splitting_a_comprehension() {
        let source = "\
func count xs =>
  return #[x | x <- xs, case x of
    $Just _ => true
    _ => false].length
";
        let expected = "\
func count xs =>
  return #[
    x | x <- xs, case x of
      $Just _ => true
      _ => false
  ].length
";
        assert_eq!(format_source(source), expected);
        assert_eq!(format_source(expected), expected);
    }

    #[test]
    fn formats_in_place_update_for_loops() {
        let src = "\
func demo (own xs: #[U32]) -> (own pairs: #[(U32, U32)]) -> (own code: %[Instr]): U32 =>
  for x := in xs: x := self + 1
  for[outer] (k, v) := in pairs:
    if k == 0: continue[outer]
    v := self + k
  for $Call fn_id := in code:
    fn_id := self + 1
  return xs.length
";
        let out = format_source(src);
        assert_eq!(out, src);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn formats_tuple_destructuring_rebind() {
        let ugly = "func swap_demo (x: U32) -> (y: U32): U32 =>\n  let a=x\n  let b=y\n  (a,b):=(b,a)\n  (a,_):=(a+1,0)\n  (a,let popped):=self.pop_front\n  (let (p,q),b):=((1,2),self+1)\n  return a+b+p+q\n";
        let expected = "func swap_demo (x: U32) -> (y: U32): U32 =>\n  let a = x\n  let b = y\n  (a, b) := (b, a)\n  (a, _) := (a + 1, 0)\n  (a, let popped) := self.pop_front\n  (let (p, q), b) := ((1, 2), self + 1)\n  return a + b + p + q\n";
        let out = format_source(ugly);
        assert_eq!(out, expected);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn formats_use_pattern_destructuring() {
        let ugly = "func demo (opt: Maybe (U32, U32)): Maybe U32 => do try:\n  use (a,b):(U32,U32)<-opt\n  use {x,y}<-$Just {x:a,y:b}\n  return $Just (x+y)\n";
        let expected = "func demo (opt: Maybe (U32, U32)): Maybe U32 => do try:\n  use (a, b): (U32, U32) <- opt\n  use { x, y } <- $Just { x: a, y: b }\n  return $Just (x + y)\n";
        let out = format_source(ugly);
        assert_eq!(out, expected);
        assert_eq!(format_source(&out), out);
    }

    #[test]
    fn formats_bare_stream_comprehensions() {
        let ugly = "\
func demo (xs: #[U32]): U32 =>
  let odd = [x&1|x<-xs,if x>0]
  let total = flow.sum<|[x+1|x<-xs]
  return total + flow.count odd
";
        let expected = "\
func demo (xs: #[U32]): U32 =>
  let odd = [x & 1 | x <- xs, if x > 0]
  let total = flow.sum <| [x + 1 | x <- xs]
  return total + flow.count odd
";
        let out = format_source(ugly);
        assert_eq!(out, expected);
        assert_eq!(format_source(&out), out);
    }
}
