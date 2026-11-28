#![forbid(unsafe_code)]

use crate::diag::{JsonValue, json_escape, parse_json};
use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DepSpec {
    Path(String),
    Git { url: String, git_ref: Option<String> },
}

#[derive(Clone, Debug, Default)]
pub struct Manifest {
    pub name: Option<String>,
    pub prelude: Option<String>,
    pub dependencies: BTreeMap<String, DepSpec>,
}

pub fn valid_pkg_name(name: &str) -> bool {
    if name.is_empty() {
        return false;
    }
    let bytes = name.as_bytes();
    if !bytes[0].is_ascii_alphabetic() {
        return false;
    }
    bytes
        .iter()
        .all(|b| b.is_ascii_alphanumeric() || *b == b'_' || *b == b'-')
}

pub fn load_manifest(path: &Path) -> Result<Manifest, String> {
    let text = fs::read_to_string(path)
        .map_err(|e| format!("Failed to read {}: {e}", path.display()))?;
    let json = parse_json(&text)
        .map_err(|e| format!("Invalid JSON in {}: {e}", path.display()))?;
    let obj = json
        .as_object()
        .ok_or_else(|| format!("{}: root must be a JSON object", path.display()))?;
    let mut m = Manifest::default();
    if let Some(n) = obj.get("name").and_then(|v| v.as_str()) {
        m.name = Some(n.to_string());
    }
    if let Some(p) = obj.get("prelude") {
        match p {
            JsonValue::Null => m.prelude = Some("none".to_string()),
            JsonValue::Str(s) => m.prelude = Some(s.clone()),
            _ => return Err(format!("{}: `prelude` must be a string or null", path.display())),
        }
    }
    if let Some(deps) = obj.get("dependencies").and_then(|v| v.as_object()) {
        for (k, v) in deps {
            if !valid_pkg_name(k) {
                return Err(format!("Invalid dependency name `{k}`"));
            }
            match v {
                JsonValue::Str(url) => {
                    let (u, r) = split_git_ref(url);
                    m.dependencies.insert(
                        k.clone(),
                        DepSpec::Git {
                            url: u,
                            git_ref: r,
                        },
                    );
                }
                JsonValue::Object(spec) => {
                    if let Some(p) = spec.get("path").and_then(|x| x.as_str()) {
                        m.dependencies.insert(k.clone(), DepSpec::Path(p.to_string()));
                    } else if let Some(u) = spec.get("git").and_then(|x| x.as_str()) {
                        let r = spec.get("ref").and_then(|x| x.as_str()).map(|s| s.to_string());
                        m.dependencies.insert(
                            k.clone(),
                            DepSpec::Git {
                                url: u.to_string(),
                                git_ref: r,
                            },
                        );
                    } else {
                        return Err(format!("Dependency `{k}` must specify `path` or `git`"));
                    }
                }
                _ => return Err(format!("Invalid dependency spec for `{k}`")),
            }
        }
    }
    Ok(m)
}

fn split_git_ref(spec: &str) -> (String, Option<String>) {
    if let Some((u, r)) = spec.rsplit_once('#')
        && !u.is_empty()
        && !r.is_empty()
    {
        return (u.to_string(), Some(r.to_string()));
    }
    (spec.to_string(), None)
}

pub fn render_manifest(m: &Manifest) -> String {
    let mut fields = Vec::new();
    if let Some(name) = &m.name {
        fields.push(format!("  \"name\": {}", json_escape(name)));
    }
    if let Some(prelude) = &m.prelude {
        if prelude == "none" {
            fields.push("  \"prelude\": null".to_string());
        } else {
            fields.push(format!("  \"prelude\": {}", json_escape(prelude)));
        }
    }
    if m.dependencies.is_empty() {
        fields.push("  \"dependencies\": {}".to_string());
    } else {
        let mut deps = Vec::new();
        for (k, v) in &m.dependencies {
            let val = match v {
                DepSpec::Path(p) => format!("{{ \"path\": {} }}", json_escape(p)),
                DepSpec::Git { url, git_ref } => match git_ref {
                    Some(r) => format!(
                        "{{ \"git\": {}, \"ref\": {} }}",
                        json_escape(url),
                        json_escape(r)
                    ),
                    None => json_escape(url),
                },
            };
            deps.push(format!("    {}: {val}", json_escape(k)));
        }
        fields.push(format!("  \"dependencies\": {{\n{}\n  }}", deps.join(",\n")));
    }
    format!("{{\n{}\n}}\n", fields.join(",\n"))
}

fn manifest_path() -> Result<PathBuf, String> {
    env::current_dir()
        .map(|d| d.join("squid.json"))
        .map_err(|e| format!("Cannot read current directory: {e}"))
}

fn pkg_usage() {
    println!(
        "Usage:\n\
         \x20 squid pkg init [NAME]                   Create squid.json and starter main.sq\n\
         \x20 squid pkg add <NAME> --path <DIR>       Add a local path dependency\n\
         \x20 squid pkg add <NAME> <GIT_URL[#REF]>    Add a git dependency\n\
         \x20 squid pkg remove <NAME>                 Remove a dependency from squid.json\n\
         \x20 squid pkg install                       Fetch git deps & verify path deps\n\
         \x20 squid pkg list                          Show configured dependencies\n\
         \x20 squid pkg check                         Validate squid.json and resolved paths"
    );
}

pub fn cmd_pkg(args: &[String]) -> i32 {
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help") {
        pkg_usage();
        return 0;
    }

    let sub = args[0].as_str();
    let rest = &args[1..];

    match sub {
        "init" => {
            let path = match manifest_path() {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            if path.exists() {
                eprintln!("squid.json already exists in this directory");
                return 1;
            }
            let cwd = path.parent().unwrap_or_else(|| Path::new("."));
            let default_name = cwd
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("squid-app")
                .to_string();
            let name = rest.first().cloned().unwrap_or(default_name);
            let m = Manifest {
                name: Some(name.clone()),
                prelude: None,
                dependencies: BTreeMap::new(),
            };
            if let Err(e) = fs::write(&path, render_manifest(&m)) {
                eprintln!("Failed to write {}: {e}", path.display());
                return 1;
            }
            let main_sq = cwd.join("main.sq");
            if !main_sq.exists() {
                let starter = format!(
                    "// {name}\nio main (): U32 => return 42\n"
                );
                let _ = fs::write(&main_sq, starter);
                println!("Created squid.json and main.sq");
            } else {
                println!("Created squid.json");
            }
            0
        }
        "add" => {
            if rest.len() < 2 {
                eprintln!("Usage: squid pkg add <NAME> (--path <DIR> | <GIT_URL[#REF]>)");
                return 2;
            }
            let name = &rest[0];
            if !valid_pkg_name(name) {
                eprintln!("Invalid package name `{name}`");
                return 2;
            }
            let spec = if rest[1] == "--path" {
                let Some(dir) = rest.get(2) else {
                    eprintln!("Missing directory for --path");
                    return 2;
                };
                DepSpec::Path(dir.clone())
            } else {
                let (u, r) = split_git_ref(&rest[1]);
                let explicit_ref = if rest.get(2).map(|s| s.as_str()) == Some("--ref") {
                    rest.get(3).cloned()
                } else {
                    None
                };
                DepSpec::Git {
                    url: u,
                    git_ref: explicit_ref.or(r),
                }
            };
            let path = match manifest_path() {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            let mut m = if path.exists() {
                match load_manifest(&path) {
                    Ok(m) => m,
                    Err(e) => {
                        eprintln!("{e}");
                        return 1;
                    }
                }
            } else {
                Manifest::default()
            };
            m.dependencies.insert(name.clone(), spec);
            if let Err(e) = fs::write(&path, render_manifest(&m)) {
                eprintln!("Failed to write {}: {e}", path.display());
                return 1;
            }
            println!("Added dependency `{name}` to squid.json");
            0
        }
        "remove" => {
            let Some(name) = rest.first() else {
                eprintln!("Usage: squid pkg remove <NAME>");
                return 2;
            };
            let path = match manifest_path() {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            let mut m = match load_manifest(&path) {
                Ok(m) => m,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            if m.dependencies.remove(name).is_none() {
                eprintln!("Dependency `{name}` not found in squid.json");
                return 1;
            }
            if let Err(e) = fs::write(&path, render_manifest(&m)) {
                eprintln!("Failed to write {}: {e}", path.display());
                return 1;
            }
            println!("Removed dependency `{name}` from squid.json");
            0
        }
        "list" => {
            let path = match manifest_path() {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            let m = match load_manifest(&path) {
                Ok(m) => m,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            if m.dependencies.is_empty() {
                println!("No dependencies in squid.json");
                return 0;
            }
            for (k, v) in &m.dependencies {
                match v {
                    DepSpec::Path(p) => println!("  {k} -> path:{p}"),
                    DepSpec::Git { url, git_ref } => match git_ref {
                        Some(r) => println!("  {k} -> git:{url}#{r}"),
                        None => println!("  {k} -> git:{url}"),
                    },
                }
            }
            0
        }
        "check" | "install" => {
            let path = match manifest_path() {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            let root = path.parent().unwrap_or_else(|| Path::new("."));
            let m = match load_manifest(&path) {
                Ok(m) => m,
                Err(e) => {
                    eprintln!("{e}");
                    return 1;
                }
            };
            let mut lock_entries = Vec::new();
            let mut ok = true;
            for (k, v) in &m.dependencies {
                match v {
                    DepSpec::Path(rel) => {
                        let target = root.join(rel);
                        if !target.exists() {
                            eprintln!("Missing path dependency `{k}` at {}", target.display());
                            ok = false;
                        } else {
                            println!("ok   {k} -> {}", target.display());
                        }
                    }
                    DepSpec::Git { url, git_ref } => {
                        let dest = root.join(".squid").join("packages").join(k);
                        if sub == "check" {
                            if dest.is_dir() {
                                println!("ok   {k} -> {}", dest.display());
                            } else {
                                eprintln!("Git dependency `{k}` not installed; run `squid pkg install`");
                                ok = false;
                            }
                            continue;
                        }
                        if let Some(parent) = dest.parent() {
                            let _ = fs::create_dir_all(parent);
                        }
                        let status = if dest.is_dir() {
                            Command::new("git")
                                .args(["-C", &dest.to_string_lossy(), "fetch", "--quiet"])
                                .status()
                        } else {
                            Command::new("git")
                                .args(["clone", "--quiet", url, &dest.to_string_lossy()])
                                .status()
                        };
                        match status {
                            Ok(s) if s.success() => {
                                if let Some(r) = git_ref {
                                    let co = Command::new("git")
                                        .args(["-C", &dest.to_string_lossy(), "checkout", "--quiet", r])
                                        .status();
                                    if !co.is_ok_and(|c| c.success()) {
                                        eprintln!("Failed to checkout ref `{r}` for `{k}`");
                                        ok = false;
                                        continue;
                                    }
                                }
                                let rev = Command::new("git")
                                    .args(["-C", &dest.to_string_lossy(), "rev-parse", "HEAD"])
                                    .output()
                                    .ok()
                                    .and_then(|o| String::from_utf8(o.stdout).ok())
                                    .map(|s| s.trim().to_string())
                                    .unwrap_or_default();
                                lock_entries.push(format!(
                                    "    {}: {{ \"source\": {}, \"ref\": {}, \"revision\": {} }}",
                                    json_escape(k),
                                    json_escape(url),
                                    json_escape(git_ref.as_deref().unwrap_or("HEAD")),
                                    json_escape(&rev)
                                ));
                                println!("ok   {k} @ {} ({})", &rev[..rev.len().min(12)], dest.display());
                            }
                            Ok(_) | Err(_) => {
                                eprintln!("Failed to fetch git dependency `{k}` from {url}");
                                ok = false;
                            }
                        }
                    }
                }
            }
            if sub == "install" && ok && !lock_entries.is_empty() {
                let lock = format!(
                    "{{\n  \"version\": 1,\n  \"packages\": {{\n{}\n  }}\n}}\n",
                    lock_entries.join(",\n")
                );
                let _ = fs::write(root.join("squid.lock"), lock);
            }
            if ok { 0 } else { 1 }
        }
        other => {
            eprintln!("Unknown `squid pkg` subcommand `{other}`");
            pkg_usage();
            2
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{DepSpec, Manifest, load_manifest, render_manifest, valid_pkg_name};
    use std::collections::BTreeMap;
    use std::fs;

    #[test]
    fn manifest_round_trip() {
        assert!(valid_pkg_name("ink"));
        assert!(valid_pkg_name("my_lib-2"));
        assert!(!valid_pkg_name("123bad"));
        let mut deps = BTreeMap::new();
        deps.insert("ink".to_string(), DepSpec::Path("../ink".to_string()));
        deps.insert(
            "ext".to_string(),
            DepSpec::Git {
                url: "https://example.com/ext.git".to_string(),
                git_ref: Some("v1.0".to_string()),
            },
        );
        let m = Manifest {
            name: Some("demo".to_string()),
            prelude: None,
            dependencies: deps,
        };
        let rendered = render_manifest(&m);
        let tmp = std::env::temp_dir().join(format!("squid-pkg-test-{}.json", std::process::id()));
        fs::write(&tmp, &rendered).unwrap();
        let parsed = load_manifest(&tmp).unwrap();
        let _ = fs::remove_file(&tmp);
        assert_eq!(parsed.name.as_deref(), Some("demo"));
        assert_eq!(parsed.dependencies, m.dependencies);
    }
}
