#![forbid(unsafe_code)]

use std::fs;
use std::path::Path;

struct GuideTopic {
    name: &'static str,
    summary: &'static str,
    file: &'static str,
    heading_prefix: Option<&'static str>,
}

const GUIDE_TOPICS: &[GuideTopic] = &[
    GuideTopic {
        name: "rules",
        summary: "Top 10 syntax and ownership rules",
        file: "CHEATSHEET.md",
        heading_prefix: Some("## 1. "),
    },
    GuideTopic {
        name: "types",
        summary: "Scalars, literals, collections, and stdlib modules",
        file: "CHEATSHEET.md",
        heading_prefix: Some("## 2. "),
    },
    GuideTopic {
        name: "control",
        summary: "Functions, currying, control flow, and patterns",
        file: "CHEATSHEET.md",
        heading_prefix: Some("## 3. "),
    },
    GuideTopic {
        name: "collections",
        summary: "Choosing #[T], #[n; T], &[T], %[T], ~[T], and *T",
        file: "IDIOMS.md",
        heading_prefix: Some("## 1. "),
    },
    GuideTopic {
        name: "ownership",
        summary: "Zero-copy borrowing, own parameters, := self, copy, @freeze, fork, region:",
        file: "IDIOMS.md",
        heading_prefix: Some("## 2. "),
    },
    GuideTopic {
        name: "simd",
        summary: "spark SIMD, par_spark, par_reduce, exact reductions, range-push, #kernel, #process",
        file: "IDIOMS.md",
        heading_prefix: Some("## 4. "),
    },
    GuideTopic {
        name: "operators",
        summary: "Pipelines (|>), custom operators, and backtick infix",
        file: "IDIOMS.md",
        heading_prefix: Some("## 5. "),
    },
    GuideTopic {
        name: "effects",
        summary: "Algebraic effects, handlers, layer composition, deterministic tests",
        file: "IDIOMS.md",
        heading_prefix: Some("## 6. "),
    },
    GuideTopic {
        name: "comptime",
        summary: "#for #fields, #variants, #if, @[...] tags, and is opaque",
        file: "IDIOMS.md",
        heading_prefix: Some("## 7. "),
    },
    GuideTopic {
        name: "errors",
        summary: "Maybe, Result, flat error handling, and anti-patterns",
        file: "IDIOMS.md",
        heading_prefix: Some("## 8. "),
    },
    GuideTopic {
        name: "cli",
        summary: "CLI commands, flags, running, testing, and diagnostics",
        file: "CHEATSHEET.md",
        heading_prefix: Some("## 7. "),
    },
    GuideTopic {
        name: "cheatsheet",
        summary: "Full one-page syntax cheatsheet (same as --cheatsheet)",
        file: "CHEATSHEET.md",
        heading_prefix: None,
    },
    GuideTopic {
        name: "idioms",
        summary: "Full idiomatic Squid patterns guide (same as --idioms)",
        file: "IDIOMS.md",
        heading_prefix: None,
    },
];

pub fn format_guide_topic_list() -> String {
    let mut lines = vec![
        "Usage: squid guide [--cheatsheet | --idioms | --list | <topic>]".to_string(),
        String::new(),
        "Documents:".to_string(),
        "  (no args)    Full executable language guide (docs/language/guide.md)".to_string(),
        "  --cheatsheet Condensed one-page syntax cheatsheet (CHEATSHEET.md)".to_string(),
        "  --idioms     Idiomatic Squid patterns and layout selection (IDIOMS.md)".to_string(),
        "  --list       List available documents and focused topics".to_string(),
        String::new(),
        "Topics (run `squid guide <topic>`):".to_string(),
    ];
    for t in GUIDE_TOPICS {
        lines.push(format!("  {:<12} {}", t.name, t.summary));
    }
    lines.join("\n")
}

fn extract_markdown_section(doc: &str, heading_prefix: &str) -> Option<String> {
    let needle = format!("\n{heading_prefix}");
    let section_start = if doc.starts_with(heading_prefix) {
        0
    } else {
        doc.find(&needle)? + 1
    };
    let search_from = section_start + heading_prefix.len();
    let end = doc[search_from..]
        .find("\n## ")
        .map(|rel| search_from + rel)
        .unwrap_or(doc.len());
    Some(doc[section_start..end].trim_end().to_string())
}

pub fn run_guide(root: &Path, args: &[String]) -> i32 {
    if args.is_empty() {
        let path = root.join("docs").join("language").join("guide.md");
        return print_file(&path);
    }
    if args.len() == 1 {
        let arg = args[0].as_str();
        match arg {
            "--help" | "-h" | "--list" => {
                println!("{}", format_guide_topic_list());
                return 0;
            }
            "--cheatsheet" => return print_file(&root.join("CHEATSHEET.md")),
            "--idioms" => return print_file(&root.join("IDIOMS.md")),
            _ if !arg.starts_with('-') => {
                let key = arg.to_ascii_lowercase();
                let Some(topic) = GUIDE_TOPICS.iter().find(|t| t.name == key) else {
                    eprintln!("Unknown guide topic: {arg}\n\n{}", format_guide_topic_list());
                    return 1;
                };
                let path = root.join(topic.file);
                let Ok(doc) = fs::read_to_string(&path) else {
                    eprintln!("Could not read {}", path.display());
                    return 1;
                };
                match topic.heading_prefix {
                    Some(prefix) => match extract_markdown_section(&doc, prefix) {
                        Some(section) => {
                            println!("{section}");
                            return 0;
                        }
                        None => {
                            eprintln!("Guide topic section missing: {}", topic.name);
                            return 1;
                        }
                    },
                    None => {
                        println!("{}", doc.trim_end());
                        return 0;
                    }
                }
            }
            _ => {}
        }
    }
    eprintln!("{}", format_guide_topic_list());
    2
}

pub fn run_explain(root: &Path, args: &[String]) -> i32 {
    let handbook_path = root
        .join("skills")
        .join("squid-diagnostics")
        .join("SKILL.md");
    let Ok(doc) = fs::read_to_string(&handbook_path) else {
        eprintln!(
            "Could not read diagnostic handbook at {}",
            handbook_path.display()
        );
        return 1;
    };
    let entries = parse_diagnostic_handbook(&doc);
    if args.is_empty() || (args.len() == 1 && matches!(args[0].as_str(), "--list" | "-h" | "--help")) {
        println!("Squid diagnostic codes (run `squid explain <CODE>`):");
        for (code, summary, _) in &entries {
            println!("  {:<26} {summary}", code);
        }
        return 0;
    }
    if args.len() == 1 {
        let query = args[0].trim().replace('-', "_");
        let query = squid_cli::diag::diagnostic_topic(&query).unwrap_or(&query);
        if let Some((_, _, section)) = entries
            .iter()
            .find(|(code, _, _)| code.eq_ignore_ascii_case(query))
        {
            println!("{section}");
            return 0;
        }
        eprintln!("Unknown diagnostic code: {}\n", args[0]);
        eprintln!("Available codes:");
        for (code, summary, _) in &entries {
            eprintln!("  {:<26} {summary}", code);
        }
        return 1;
    }
    eprintln!("Usage: squid explain [<CODE> | --list]");
    2
}

fn parse_diagnostic_handbook(doc: &str) -> Vec<(String, String, String)> {
    let mut entries = Vec::new();
    let lines: Vec<&str> = doc.lines().collect();
    let mut i = 0usize;
    while i < lines.len() {
        if let Some(rest) = lines[i].strip_prefix("## ") {
            let code = rest.trim().to_string();
            if !code.is_empty() && code.chars().all(|c| c.is_ascii_uppercase() || c == '_' || c.is_ascii_digit()) {
                let start = i;
                i += 1;
                let mut summary = String::new();
                while i < lines.len() && !lines[i].starts_with("## ") {
                    if summary.is_empty() {
                        if let Some(cause) = lines[i].trim().strip_prefix("**Cause:**") {
                            summary = cause.trim().to_string();
                        }
                    }
                    i += 1;
                }
                let section = lines[start..i].join("\n").trim_end_matches("---").trim_end().to_string();
                entries.push((code, summary, section));
                continue;
            }
        }
        i += 1;
    }
    entries
}

fn print_file(path: &Path) -> i32 {
    match fs::read_to_string(path) {
        Ok(content) => {
            println!("{}", content.trim_end());
            0
        }
        Err(err) => {
            eprintln!("Failed to read {}: {err}", path.display());
            1
        }
    }
}
