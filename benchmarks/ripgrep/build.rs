fn main() {
    const ARCHIVE: &str = "SQUID_SEARCH_SCANNER_ARCHIVE";
    println!("cargo:rustc-check-cfg=cfg(linked_scanner)");
    println!("cargo:rerun-if-env-changed={ARCHIVE}");
    if let Some(archive) = std::env::var_os(ARCHIVE) {
        let archive = std::path::PathBuf::from(archive);
        println!("cargo:rerun-if-changed={}", archive.display());
        println!("cargo:rustc-cfg=linked_scanner");
        println!("cargo:rustc-link-arg={}", archive.display());
    }
}
