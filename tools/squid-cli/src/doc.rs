#![forbid(unsafe_code)]

use crate::diag::{JsonValue, parse_json};
use crate::{Toolchain, fill_project_defaults, run_squidc};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct DocItem {
    #[allow(dead_code)]
    pub kind: String,
    pub name: String,
    pub signature: String,
    pub doc: String,
    pub is_private: bool,
    pub start: usize,
}

#[derive(Clone, Debug)]
pub struct DocModule {
    pub filename: String,
    pub display_name: String,
    pub is_prelude: bool,
    pub module_doc: String,
    pub items: Vec<DocItem>,
}

/// Extract leading `//!` module doc comments from source text.
pub fn extract_module_doc(source: &str) -> String {
    let mut lines = Vec::new();
    for line in source.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("//!") {
            lines.push(rest.strip_prefix(' ').unwrap_or(rest).to_string());
        } else if trimmed.is_empty() && !lines.is_empty() {
            break;
        } else if !trimmed.is_empty() {
            break;
        }
    }
    lines.join("\n")
}

/// Extract leading `///` or `//` doc comments immediately above byte offset `start`.
pub fn extract_item_doc(source: &str, start: usize) -> String {
    let clamped = start.min(source.len());
    let prefix = &source[..clamped];
    let mut lines: Vec<&str> = prefix.lines().collect();
    // If `start` is in the middle of a line (not at column 0), drop the partial line.
    if !prefix.ends_with('\n') && !lines.is_empty() {
        lines.pop();
    }
    let mut docs = Vec::new();
    while let Some(line) = lines.pop() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("///") {
            docs.push(rest.strip_prefix(' ').unwrap_or(rest).to_string());
        } else if let Some(rest) = trimmed.strip_prefix("//") {
            if rest.starts_with('!') {
                break;
            }
            docs.push(rest.strip_prefix(' ').unwrap_or(rest).to_string());
        } else {
            break;
        }
    }
    docs.reverse();
    docs.join("\n")
}

fn format_type_decl(ty: &JsonValue) -> String {
    let name = ty.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let kind = ty.get("kind").and_then(|v| v.as_str()).unwrap_or("data");
    let params: Vec<&str> = ty
        .get("params")
        .and_then(|v| v.as_array())
        .map(|arr| arr.iter().filter_map(|v| v.as_str()).collect())
        .unwrap_or_default();
    let param_str = if params.is_empty() {
        String::new()
    } else if params.len() == 1 {
        format!(" {}", params[0])
    } else {
        format!(" [{}]", params.join(", "))
    };
    if kind == "alias" {
        let alias = ty.get("alias").and_then(|v| v.as_str()).unwrap_or("");
        return format!("type {name}{param_str} = {alias}");
    }
    let ctors: Vec<String> = ty
        .get("constructors")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .map(|c| {
                    let cname = c.get("name").and_then(|v| v.as_str()).unwrap_or("");
                    match c.get("payload").and_then(|v| v.as_str()) {
                        Some(p) if !p.is_empty() => format!("${cname} {p}"),
                        _ => format!("${cname}"),
                    }
                })
                .collect()
        })
        .unwrap_or_default();
    if ctors.is_empty() {
        format!("type {name}{param_str} is {kind}")
    } else {
        format!("type {name}{param_str} is {kind} = {}", ctors.join(" | "))
    }
}

fn format_value_decl(val: &JsonValue) -> String {
    let name = val.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let kind = val.get("kind").and_then(|v| v.as_str()).unwrap_or("func");
    let modifier = val.get("modifier").and_then(|v| v.as_str());
    let ty = val.get("type").and_then(|v| v.as_str()).unwrap_or("");
    match modifier {
        Some(m) if !m.is_empty() => format!("{m} {kind} {name}: {ty}"),
        _ => format!("{kind} {name}: {ty}"),
    }
}

fn format_effect_decl(eff: &JsonValue) -> String {
    let name = eff.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let ops: Vec<String> = eff
        .get("operations")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .map(|op| {
                    let oname = op.get("name").and_then(|v| v.as_str()).unwrap_or("");
                    let p = op.get("parameter").and_then(|v| v.as_str()).unwrap_or("");
                    let r = op.get("result").and_then(|v| v.as_str()).unwrap_or("");
                    format!("{oname}: {p} -> {r}")
                })
                .collect()
        })
        .unwrap_or_default();
    format!("type {name} is effect = {{ {} }}", ops.join(", "))
}

fn format_trait_decl(tr: &JsonValue) -> String {
    let name = tr.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let params: Vec<&str> = tr
        .get("params")
        .and_then(|v| v.as_array())
        .map(|arr| arr.iter().filter_map(|v| v.as_str()).collect())
        .unwrap_or_default();
    let param_str = if params.is_empty() {
        String::new()
    } else {
        format!(" {}", params.join(" "))
    };
    format!("type {name}{param_str} is contract")
}

/// Parse `doc_module` JSON lines emitted by `squidc doc-project`.
pub fn parse_doc_modules(stdout: &str, root: &Path) -> Vec<DocModule> {
    let mut modules = Vec::new();
    for line in stdout.lines() {
        let trimmed = line.trim();
        if !trimmed.starts_with('{') {
            continue;
        }
        let Ok(json) = parse_json(trimmed) else {
            continue;
        };
        if json.get("kind").and_then(|v| v.as_str()) != Some("doc_module") {
            continue;
        }
        let filename = json
            .get("filename")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let is_prelude = json
            .get("is_prelude")
            .and_then(|v| match v {
                JsonValue::Bool(b) => Some(*b),
                _ => None,
            })
            .unwrap_or(false);
        let source = fs::read_to_string(&filename).unwrap_or_default();
        let module_doc = extract_module_doc(&source);
        let display_name = Path::new(&filename)
            .strip_prefix(root)
            .map(|p| p.to_string_lossy().replace('\\', "/"))
            .unwrap_or_else(|_| {
                Path::new(&filename)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or(&filename)
                    .to_string()
            });

        let mut items = Vec::new();

        if let Some(types) = json.get("types").and_then(|v| v.as_array()) {
            for ty in types {
                let name = ty.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let start = ty.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                let is_private = matches!(ty.get("private"), Some(JsonValue::Bool(true)));
                items.push(DocItem {
                    kind: "type".to_string(),
                    name,
                    signature: format_type_decl(ty),
                    doc: extract_item_doc(&source, start),
                    is_private,
                    start,
                });
            }
        }
        if let Some(effects) = json.get("effects").and_then(|v| v.as_array()) {
            for eff in effects {
                let name = eff.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let start = eff.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                let is_private = matches!(eff.get("private"), Some(JsonValue::Bool(true)));
                items.push(DocItem {
                    kind: "effect".to_string(),
                    name,
                    signature: format_effect_decl(eff),
                    doc: extract_item_doc(&source, start),
                    is_private,
                    start,
                });
            }
        }
        if let Some(traits) = json.get("traits").and_then(|v| v.as_array()) {
            for tr in traits {
                let name = tr.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let start = tr.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                let is_private = matches!(tr.get("private"), Some(JsonValue::Bool(true)));
                items.push(DocItem {
                    kind: "contract".to_string(),
                    name,
                    signature: format_trait_decl(tr),
                    doc: extract_item_doc(&source, start),
                    is_private,
                    start,
                });
            }
        }
        if let Some(vals) = json.get("values").and_then(|v| v.as_array()) {
            for val in vals {
                let name = val.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let kind = val.get("kind").and_then(|v| v.as_str()).unwrap_or("func").to_string();
                let start = val.get("start").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
                let is_private = matches!(val.get("private"), Some(JsonValue::Bool(true)));
                items.push(DocItem {
                    kind,
                    name,
                    signature: format_value_decl(val),
                    doc: extract_item_doc(&source, start),
                    is_private,
                    start,
                });
            }
        }

        items.sort_by_key(|it| it.start);
        modules.push(DocModule {
            filename,
            display_name,
            is_prelude,
            module_doc,
            items,
        });
    }
    modules
}

/// Run `squidc doc-project` on an entry file and return parsed modules.
pub fn query_doc_modules(
    tc: &Toolchain,
    entry: &Path,
    include_private: bool,
    extra_opts: &[String],
) -> Result<(Vec<DocModule>, String), String> {
    let mut opts = extra_opts.to_vec();
    fill_project_defaults(tc, entry, &mut opts);
    let mut args = vec![
        "doc-project".to_string(),
        entry.to_string_lossy().into_owned(),
    ];
    if include_private {
        args.push("--include-private".to_string());
    }
    args.extend(opts);
    let res = run_squidc(tc, &args)?;
    let modules = parse_doc_modules(&res.stdout, &tc.root);
    Ok((modules, res.stdout))
}

fn html_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
    }
    out
}

fn render_module_markdown(m: &DocModule) -> String {
    let mut out = format!("# `{}`\n\n", m.display_name);
    if !m.module_doc.is_empty() {
        out.push_str(&m.module_doc);
        out.push_str("\n\n");
    }
    for item in &m.items {
        out.push_str(&format!("## `{}`\n\n```squid\n{}\n```\n\n", item.name, item.signature));
        if !item.doc.is_empty() {
            out.push_str(&item.doc);
            out.push_str("\n\n");
        }
    }
    out
}

fn render_html_site(modules: &[DocModule]) -> String {
    let mut body = String::new();
    let mut nav = String::new();
    for (idx, m) in modules.iter().enumerate() {
        let anchor = format!("mod-{idx}");
        nav.push_str(&format!(
            "<li><a href=\"#{anchor}\">{}</a> ({})</li>\n",
            html_escape(&m.display_name),
            m.items.len()
        ));
        body.push_str(&format!(
            "<section id=\"{anchor}\" class=\"mod\"><h2>{}</h2>\n",
            html_escape(&m.display_name)
        ));
        if !m.module_doc.is_empty() {
            body.push_str(&format!("<p class=\"doc\">{}</p>\n", html_escape(&m.module_doc)));
        }
        for item in &m.items {
            body.push_str(&format!(
                "<article class=\"item\" data-name=\"{}\"><pre><code>{}</code></pre>",
                html_escape(&item.name.to_lowercase()),
                html_escape(&item.signature)
            ));
            if !item.doc.is_empty() {
                body.push_str(&format!("<p class=\"doc\">{}</p>", html_escape(&item.doc)));
            }
            body.push_str("</article>\n");
        }
        body.push_str("</section>\n");
    }
    format!(
        "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>Squid Documentation</title>\
        <style>body{{font-family:system-ui,sans-serif;max-width:980px;margin:2rem auto;padding:0 1rem;line-height:1.5;color:#1b2622;background:#f8faf9}}\
        pre{{background:#eef3f0;padding:.7rem 1rem;border-radius:8px;overflow-x:auto}}code{{font-family:ui-monospace,monospace}}\
        input{{width:100%;padding:.6rem .9rem;font-size:1rem;border:1px solid #c5d3cc;border-radius:8px;margin-bottom:1.2rem}}\
        .item{{border-left:3px solid #0d7c66;padding-left:.9rem;margin:.9rem 0}}.doc{{color:#395047;white-space:pre-wrap}}</style>\
        </head><body><h1>Squid API Documentation</h1>\
        <input id=\"q\" placeholder=\"Filter symbols...\" oninput=\"const v=this.value.toLowerCase();document.querySelectorAll('.item').forEach(e=>e.style.display=e.dataset.name.includes(v)||e.textContent.toLowerCase().includes(v)?'':'none')\">\
        <ul>{nav}</ul>{body}</body></html>\n"
    )
}

pub fn cmd_doc(tc: &Toolchain, args: &[String]) -> i32 {
    let mut target: Option<String> = None;
    let mut out_dir: Option<PathBuf> = None;
    let mut html = false;
    let mut include_private = false;
    let mut json = false;
    let mut search: Option<String> = None;
    let mut extra_opts: Vec<String> = Vec::new();

    let mut i = 0usize;
    while i < args.len() {
        match args[i].as_str() {
            "-h" | "--help" => {
                println!(
                    "Usage: squid doc [TARGET.sq|DIR] [--search QUERY] [--out DIR [--html]] [--include-private] [--json]"
                );
                return 0;
            }
            "--html" => {
                html = true;
                i += 1;
            }
            "--include-private" => {
                include_private = true;
                i += 1;
            }
            "--json" => {
                json = true;
                i += 1;
            }
            "--out" => {
                let Some(v) = args.get(i + 1) else {
                    eprintln!("Missing value for --out");
                    return 2;
                };
                out_dir = Some(PathBuf::from(v));
                i += 2;
            }
            "--search" => {
                let Some(v) = args.get(i + 1) else {
                    eprintln!("Missing value for --search");
                    return 2;
                };
                search = Some(v.clone());
                i += 2;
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
            a if a.starts_with('-') => {
                eprintln!("Unknown option for `squid doc`: {a}");
                return 2;
            }
            a => {
                target = Some(a.to_string());
                i += 1;
            }
        }
    }

    let target_path = target
        .map(PathBuf::from)
        .unwrap_or_else(|| tc.std_root.clone());

    let mut temp_umbrella: Option<PathBuf> = None;
    let entry_path = if target_path.is_dir() {
        // Synthesize a temporary umbrella module importing every non-prelude .sq file in the directory.
        let mut files: Vec<PathBuf> = match fs::read_dir(&target_path) {
            Ok(rd) => rd
                .filter_map(|e| e.ok().map(|e| e.path()))
                .filter(|p| {
                    p.extension().and_then(|s| s.to_str()) == Some("sq")
                        && !p
                            .file_name()
                            .and_then(|s| s.to_str())
                            .unwrap_or("")
                            .starts_with('_')
                        && p.file_name().and_then(|s| s.to_str()) != Some("prelude.sq")
                        && p.file_name().and_then(|s| s.to_str()) != Some("build.sq")
                })
                .collect(),
            Err(e) => {
                eprintln!("Failed to read directory {}: {e}", target_path.display());
                return 1;
            }
        };
        files.sort();
        let abs_dir = fs::canonicalize(&target_path).unwrap_or_else(|_| target_path.clone());
        let mut src = String::new();
        for (idx, f) in files.iter().enumerate() {
            let stem = f.file_stem().and_then(|s| s.to_str()).unwrap_or("m");
            src.push_str(&format!("import * as _doc_{idx} from \"./{stem}\"\n"));
        }
        src.push_str("io _doc_entry (): U32 => return 0\n");
        let umbrella = abs_dir.join(format!(".squid-doc-umbrella-{}.sq", std::process::id()));
        if let Err(e) = fs::write(&umbrella, src) {
            eprintln!("Failed to create temporary doc index: {e}");
            return 1;
        }
        temp_umbrella = Some(umbrella.clone());
        umbrella
    } else if target_path.is_file() {
        target_path
    } else {
        eprintln!("Target does not exist: {}", target_path.display());
        return 1;
    };

    let res = query_doc_modules(tc, &entry_path, include_private, &extra_opts);
    if let Some(u) = &temp_umbrella {
        let _ = fs::remove_file(u);
    }

    let (mut modules, raw_stdout) = match res {
        Ok(v) => v,
        Err(e) => {
            eprintln!("{e}");
            return 1;
        }
    };

    // Hide the synthetic umbrella module itself.
    if let Some(u) = &temp_umbrella {
        let u_str = u.to_string_lossy().into_owned();
        modules.retain(|m| m.filename != u_str);
    }

    if json {
        print!("{raw_stdout}");
        return 0;
    }

    // Deduplicate modules by filename.
    let mut dedup: BTreeMap<String, DocModule> = BTreeMap::new();
    for m in modules {
        dedup.insert(m.display_name.clone(), m);
    }
    let modules: Vec<DocModule> = dedup.into_values().collect();

    if let Some(query) = search {
        let q = query.to_lowercase();
        let mut hits = 0usize;
        for m in &modules {
            for item in &m.items {
                if item.name.to_lowercase().contains(&q)
                    || item.signature.to_lowercase().contains(&q)
                    || item.doc.to_lowercase().contains(&q)
                {
                    println!("{} :: {}", m.display_name, item.signature);
                    if !item.doc.is_empty() {
                        for line in item.doc.lines().take(2) {
                            println!("    {line}");
                        }
                    }
                    hits += 1;
                }
            }
        }
        if hits == 0 {
            println!("No symbols matched `{query}`.");
        } else {
            println!("\n{hits} match(es)");
        }
        return 0;
    }

    if let Some(dir) = out_dir {
        if let Err(e) = fs::create_dir_all(&dir) {
            eprintln!("Failed to create output directory {}: {e}", dir.display());
            return 1;
        }
        if html {
            let index = dir.join("index.html");
            if let Err(e) = fs::write(&index, render_html_site(&modules)) {
                eprintln!("Failed to write {}: {e}", index.display());
                return 1;
            }
            println!("Wrote {} ({} module(s))", index.display(), modules.len());
        } else {
            let mut idx_md = String::from("# Squid Documentation\n\n");
            for m in &modules {
                let slug = m.display_name.replace('/', "_").replace(".sq", ".md");
                let path = dir.join(&slug);
                if let Err(e) = fs::write(&path, render_module_markdown(m)) {
                    eprintln!("Failed to write {}: {e}", path.display());
                    return 1;
                }
                idx_md.push_str(&format!("- [`{}`]({slug}) ({} items)\n", m.display_name, m.items.len()));
            }
            let idx_path = dir.join("index.md");
            if let Err(e) = fs::write(&idx_path, idx_md) {
                eprintln!("Failed to write {}: {e}", idx_path.display());
                return 1;
            }
            println!("Wrote {} module doc file(s) in {}", modules.len(), dir.display());
        }
        return 0;
    }

    // Default terminal rendering: omit prelude unless explicitly requested.
    let target_is_prelude = entry_path.file_name().and_then(|s| s.to_str()) == Some("prelude.sq");
    for m in &modules {
        if m.is_prelude && !target_is_prelude && modules.len() > 1 {
            continue;
        }
        println!("=== {} ===", m.display_name);
        if !m.module_doc.is_empty() {
            println!("{}\n", m.module_doc);
        }
        for item in &m.items {
            let sig = if item.is_private {
                format!("private {}", item.signature)
            } else {
                item.signature.clone()
            };
            println!("  {sig}");
            if !item.doc.is_empty() {
                for line in item.doc.lines().take(2) {
                    println!("    // {line}");
                }
            }
        }
        println!();
    }
    0
}

#[cfg(test)]
mod tests {
    use super::{extract_item_doc, extract_module_doc, html_escape};

    #[test]
    fn extracts_module_and_item_docs() {
        let src = "//! Module summary.\n//! Second line.\n\n/// Adds two numbers.\nfunc add a -> b => a + b\n";
        assert_eq!(extract_module_doc(src), "Module summary.\nSecond line.");
        let offset = src.find("func add").unwrap();
        assert_eq!(extract_item_doc(src, offset), "Adds two numbers.");
        assert_eq!(html_escape("a < b & \"c\""), "a &lt; b &amp; &quot;c&quot;");
    }
}
