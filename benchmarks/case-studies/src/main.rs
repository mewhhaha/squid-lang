mod aot;
mod csv311;
mod pack;
mod replay;
mod thumbnails;

use anyhow::{Result, bail};
use aot::Guest;
use std::path::Path;

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [study, engine, module, output, inputs @ ..] = args.as_slice() else {
        bail!("usage: squid-case-studies STUDY squid|rust MODULE|- OUTPUT INPUT...");
    };
    let module = Path::new(module);
    let output = Path::new(output);
    let inputs: Vec<_> = inputs.iter().map(Path::new).collect();
    let mut guest = match engine.to_str() {
        Some("squid") => Some(Guest::load(module)?),
        Some("rust") => None,
        _ => bail!("expected squid or rust"),
    };
    match study.to_str() {
        Some("csv") => csv311::run(guest.as_mut(), output, &inputs),
        Some("replay") => replay::run(guest.as_mut(), output, &inputs),
        Some("thumbnail") => thumbnails::run(guest.as_mut(), output, &inputs),
        Some("pack") => pack::run(guest.as_mut(), output, &inputs),
        Some("gdev-seeds") => replay::seeds(
            guest.as_mut().expect("seed extraction uses the Gdev guest"),
            output,
            &inputs,
        ),
        _ => bail!("unknown case study"),
    }
}
