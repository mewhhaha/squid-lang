#![forbid(unsafe_code)]

use crate::diag::{JsonValue, parse_json};
use std::sync::LazyLock;

// The Goose and Rust editors ship the same language reference.
static DOCS: LazyLock<JsonValue> = LazyLock::new(|| {
    parse_json(include_str!("../../editor-docs.json")).expect("invalid Squid editor reference")
});

fn docs() -> impl Iterator<Item = [&'static str; 4]> {
    DOCS.as_array().unwrap().iter().map(|row| {
        let fields = row.as_array().unwrap();
        std::array::from_fn(|i| fields[i].as_str().unwrap())
    })
}

pub fn lookup_spec_doc(symbol: &str) -> Option<(&'static str, &'static str, &'static str)> {
    docs()
        .find(|row| row[0] == symbol && row[3] != "Squid Intrinsics")
        .map(|[_, signature, description, section]| (signature, description, section))
}

pub fn intrinsic_docs() -> impl Iterator<Item = (&'static str, &'static str, &'static str)> {
    docs()
        .filter(|row| row[3] == "Squid Intrinsics")
        .map(|[name, signature, description, _]| (name, signature, description))
}

pub fn lookup_intrinsic_doc(name: &str) -> Option<(&'static str, &'static str, &'static str)> {
    intrinsic_docs()
        .find(|(k, _, _)| *k == name)
        .map(|(_, sig, desc)| (sig, desc, "Squid Intrinsics"))
}

pub fn format_spec_hover(sig: &str, desc: &str, section: &str) -> String {
    format!("```squid\n{sig}\n```\n\n{desc}\n\n*{section}*")
}

#[cfg(test)]
mod tests {
    use super::lookup_spec_doc;

    #[test]
    fn lazy_use_hover_doc_present() {
        let (sig, desc, _) = lookup_spec_doc("<~").expect("expected hover doc for `<~`");
        assert!(sig.contains("<~"));
        assert!(desc.contains("DEPENDENT_LAZY_USE") && desc.contains("OP_BATCH"));
        let (use_sig, _, _) = lookup_spec_doc("use").expect("expected hover doc for `use`");
        assert!(use_sig.contains("<~"));
    }
}
