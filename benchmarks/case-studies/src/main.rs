mod aot;
mod pack;
mod thumbnails;

use anyhow::{Context, Result, bail, ensure};
use aot::Guest;
use std::fs;
use std::path::Path;

fn seeds(guest: &mut Guest, output: &Path, inputs: &[&Path]) -> Result<()> {
    let [save] = inputs else {
        bail!("provide one version-1 Gdev save")
    };
    let file = fs::read(save)?;
    ensure!(
        file.starts_with(b"GDEVSAVE") && file.get(8..16) == Some(&[1, 0, 0, 0, 26, 0, 0, 0]),
        "unexpected Gdev save version or schema"
    );
    let count = u32::from_le_bytes(file.get(16..20).context("short save")?.try_into()?) as usize;
    let payload = &file[20..];
    ensure!(payload.len() == count * 4, "save length mismatch");
    let output_words = guest.array("positions", 4, &[payload])?;
    ensure!(
        !output_words.is_empty() && output_words.len().is_multiple_of(8),
        "missing seed positions"
    );
    fs::write(output, &output_words)?;
    eprintln!("gdev_seed_positions={}", output_words.len() / 8);
    Ok(())
}

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [study, engine, module, output, inputs @ ..] = args.as_slice() else {
        bail!(
            "usage: squid-case-studies STUDY squid|rust|rust-32|rust-256 MODULE|- OUTPUT INPUT..."
        );
    };
    let module = Path::new(module);
    let output = Path::new(output);
    let inputs: Vec<_> = inputs.iter().map(Path::new).collect();
    // Delta batches touch small regions in a large guest reservation.
    // Use the same base-page policy in both pack engines.
    #[cfg(target_os = "linux")]
    if study == "pack" {
        unsafe {
            libc::prctl(libc::PR_SET_THP_DISABLE, 1usize, 0usize, 0usize, 0usize);
        }
    }
    if study == "thumbnail" {
        let engine = match engine.to_str() {
            Some("squid") => thumbnails::Engine::Squid(module),
            Some("rust") => thumbnails::Engine::RustFull,
            Some("rust-32") => thumbnails::Engine::RustRows(32),
            Some("rust-256") => thumbnails::Engine::RustRows(256),
            _ => bail!("expected squid, rust, rust-32, or rust-256"),
        };
        return thumbnails::run(engine, output, &inputs);
    }
    let mut guest = match engine.to_str() {
        #[cfg(linked_pack)]
        Some("squid") if study == "pack" && module == Path::new("-") => Some(Guest::linked_pack()?),
        Some("squid") => Some(Guest::load(module)?),
        Some("rust") => None,
        _ => bail!("expected squid or rust"),
    };
    match study.to_str() {
        Some("pack") => pack::run(guest.as_mut(), output, &inputs),
        Some("gdev-seeds") => seeds(
            guest.as_mut().expect("seed extraction uses the Gdev guest"),
            output,
            &inputs,
        ),
        _ => bail!("unknown case study"),
    }
}
