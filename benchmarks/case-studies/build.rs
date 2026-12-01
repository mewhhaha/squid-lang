use std::path::PathBuf;

fn main() {
    println!("cargo:rustc-check-cfg=cfg(linked_pack)");
    println!("cargo:rerun-if-env-changed=SQUID_PACK_GUEST_ARCHIVE");
    if let Some(archive) = std::env::var_os("SQUID_PACK_GUEST_ARCHIVE") {
        let archive = PathBuf::from(archive);
        println!("cargo:rerun-if-changed={}", archive.display());
        println!("cargo:rustc-cfg=linked_pack");
        println!(
            "cargo:rustc-link-arg-bin=squid-case-studies={}",
            archive.display()
        );
    }
}
