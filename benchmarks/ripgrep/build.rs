fn main() {
    const ARCHIVE: &str = "SQUID_SEARCH_SCANNER_ARCHIVE";
    const X64_OBJECT: &str = "SQUID_SEARCH_X64_OBJECT";
    println!("cargo:rustc-check-cfg=cfg(linked_scanner)");
    println!("cargo:rustc-check-cfg=cfg(linked_x64_scanner)");
    println!("cargo:rerun-if-env-changed={ARCHIVE}");
    println!("cargo:rerun-if-env-changed={X64_OBJECT}");
    let archive = std::env::var_os(ARCHIVE);
    let object = std::env::var_os(X64_OBJECT);
    assert!(
        archive.is_none() || object.is_none(),
        "link a single scanner"
    );
    if object.is_some() {
        println!("cargo:rustc-cfg=linked_x64_scanner");
    }
    if let Some(input) = archive.or(object) {
        let input = std::path::PathBuf::from(input);
        println!("cargo:rerun-if-changed={}", input.display());
        println!("cargo:rustc-cfg=linked_scanner");
        println!("cargo:rustc-link-arg={}", input.display());
    }
}
