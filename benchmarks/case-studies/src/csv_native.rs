mod csv311;

use anyhow::{Result, bail};
use std::path::Path;

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [mode, output, input] = args.as_slice() else {
        bail!("usage: csv-rust rust|rust-stream OUTPUT INPUT");
    };
    let stream = match mode.to_str() {
        Some("rust") => false,
        Some("rust-stream") => true,
        _ => bail!("expected rust or rust-stream"),
    };
    csv311::run(Path::new(output), Path::new(input), stream)
}
