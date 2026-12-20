use crate::{CompileResult, Toolchain};
use squid_cli::diag::{JsonValue, parse_json};
use squid_cli::project_client::{BuildOptions, ProjectClient};
use squid_cli::wasm_abi::{ArrayType, GuestValue, ParamType, ValueType, execution::Execution};
use std::collections::BTreeMap;
use std::fs;
use std::io::Read;
use std::path::{Component, Path, PathBuf};

struct GeneratedSource {
    source: String,
    provenance: JsonValue,
}

fn relative_path(rule: &JsonValue, field: &str) -> Result<PathBuf, String> {
    let path = rule
        .get(field)
        .and_then(JsonValue::as_str)
        .filter(|s| {
            !s.trim().is_empty() && !s.contains(['\\', ':', '\0', '\n', '\r', '*', '?', '[', ']'])
        })
        .ok_or_else(|| format!("generator {field} must name one project-relative path"))?;
    let path = PathBuf::from(path);
    if path
        .components()
        .any(|c| !matches!(c, Component::Normal(_) | Component::CurDir))
        || path.file_name().is_none()
    {
        return Err(format!("generator {field} must be a project-relative path"));
    }
    Ok(path)
}

fn confined_path(root: &Path, relative: &Path) -> Result<PathBuf, String> {
    let path = root.join(relative);
    for ancestor in path.ancestors() {
        match ancestor.canonicalize() {
            Ok(real) if real.starts_with(root) => return Ok(path),
            Ok(_) => {
                return Err(format!(
                    "generator path escapes the project: {}",
                    relative.display()
                ));
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(format!("{}: {error}", relative.display())),
        }
    }
    Err(format!(
        "cannot resolve generator path {}",
        relative.display()
    ))
}

fn bounded_input(path: &Path) -> Result<Vec<u8>, String> {
    const LIMIT: u64 = 512 * 1024;
    let mut bytes = Vec::new();
    fs::File::open(path)
        .and_then(|file| file.take(LIMIT + 1).read_to_end(&mut bytes))
        .map_err(|error| format!("{}: {error}", path.display()))?;
    if bytes.len() as u64 > LIMIT {
        return Err(format!("generator input exceeds {LIMIT} bytes"));
    }
    Ok(bytes)
}

pub(crate) fn check_if_configured(
    tc: &Toolchain,
    entry: &Path,
    flags: &[String],
) -> Result<Option<CompileResult>, String> {
    let entry = fs::canonicalize(entry).unwrap_or_else(|_| entry.to_owned());
    let Some((root, manifest)) = entry.ancestors().skip(1).find_map(|dir| {
        let path = dir.join("squid.json");
        path.is_file().then_some((dir, path))
    }) else {
        return Ok(None);
    };
    let manifest = fs::read_to_string(manifest).map_err(|error| error.to_string())?;
    let Some(manifest) = parse_json(&manifest).ok() else {
        return Ok(None);
    };
    let Some(rules) = manifest.get("generators") else {
        return Ok(None);
    };
    let rules = rules
        .as_array()
        .filter(|rules| rules.len() <= 4096)
        .ok_or("generators must be an array of up to 4096 rules")?;
    if rules.is_empty() {
        return Ok(None);
    }

    let compiler = tc.require_squidc()?;
    let options = BuildOptions::from_project_flags(flags)?;
    let mut generated = BTreeMap::new();
    for rule in rules {
        let fields = rule.as_object().ok_or("generator rule must be an object")?;
        if let Some(key) = fields.keys().find(|key| {
            !matches!(
                key.as_str(),
                "module" | "input" | "generator" | "exportName" | "inputMode"
            )
        }) {
            return Err(format!("unsupported generator rule field: {key}"));
        }
        let module = relative_path(rule, "module")?;
        let input = relative_path(rule, "input")?;
        let generator = relative_path(rule, "generator")?;
        let module_name = module.to_str().ok_or("invalid generator module name")?;
        let filename = if module.extension().is_some_and(|ext| ext == "sq") {
            module.clone()
        } else {
            PathBuf::from(format!("{module_name}.sq"))
        };
        let filename = confined_path(root, &filename)?;
        if filename.exists() || generated.contains_key(&filename) {
            return Err(format!("duplicate generated source {}", filename.display()));
        }
        let input_bytes = bounded_input(&confined_path(root, &input)?)?;
        let export = match rule.get("exportName") {
            None => "generate",
            Some(value) => value.as_str().ok_or("invalid generator exportName")?,
        };
        let generator_path = confined_path(root, &generator)?;
        let mut client =
            ProjectClient::open_with_compiler(compiler, &generator_path, options.clone())?;
        let built = client.build()?;
        client.close()?;
        let bytes = built.wasm.ok_or_else(|| {
            format!(
                "could not compile generator {}: {:?}",
                generator.display(),
                built.diagnostics
            )
        })?;

        let engine = Execution::generator()?;
        let guest = engine.load(&bytes)?;
        let function = guest
            .abi()
            .and_then(|abi| abi.functions.iter().find(|f| f.name == export))
            .ok_or_else(|| format!("generator export {export} missing"))?;
        if !matches!(
            function.parameter,
            ParamType::Value(ValueType::Array(ArrayType::U32) | ValueType::View(ArrayType::U32))
        ) {
            return Err("generator must accept Text".into());
        }
        let argument = match rule.get("inputMode") {
            None => input_bytes.into_iter().map(u32::from).collect(),
            Some(value) => match value.as_str() {
                Some("bytes") => input_bytes.into_iter().map(u32::from).collect(),
                Some("text") => std::str::from_utf8(&input_bytes)
                    .map_err(|e| e.to_string())?
                    .chars()
                    .map(u32::from)
                    .collect(),
                _ => return Err("generator inputMode must be bytes or text".into()),
            },
        };
        let result = guest
            .invoke(
                export,
                &GuestValue::ArrayU32(argument),
                function.result.clone(),
                None,
            )
            .map_err(|error| error.to_string())?;
        let GuestValue::ArrayU32(words) = result else {
            return Err("generator must return Text".into());
        };
        let source = words
            .into_iter()
            .map(|word| char::from_u32(word).ok_or("invalid generator Text Unicode scalar"))
            .collect::<Result<String, _>>()?;
        generated.insert(
            filename,
            GeneratedSource {
                source,
                provenance: JsonValue::Object(BTreeMap::from([
                    ("stage".into(), "stage0".into()),
                    ("phase".into(), "generated_source".into()),
                    ("module".into(), module_name.into()),
                    ("input".into(), input.to_string_lossy().into_owned().into()),
                    (
                        "generator".into(),
                        generator.to_string_lossy().into_owned().into(),
                    ),
                ])),
            },
        );
    }

    let mut client = ProjectClient::open_with_compiler(compiler, &entry, options)?;
    for (path, generated) in &generated {
        client.update(path, &generated.source);
    }
    let result = client.check()?;
    client.close()?;
    let mut stdout = String::new();
    for mut record in result.records {
        if record.get("kind").and_then(JsonValue::as_str) == Some("diagnostic")
            && let Some(file) = record.get("filename").and_then(JsonValue::as_str)
            && let Some(source) = generated.get(Path::new(file))
            && let JsonValue::Object(fields) = &mut record
        {
            fields.insert("virtual_source".into(), source.source.clone().into());
            fields.insert("provenance".into(), source.provenance.clone());
        }
        stdout.push_str(&record.to_json());
        stdout.push('\n');
    }
    Ok(Some(CompileResult {
        success: result.ok,
        stdout,
        stderr: result.stderr,
    }))
}
