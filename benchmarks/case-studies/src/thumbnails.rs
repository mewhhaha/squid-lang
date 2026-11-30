use crate::aot::Guest;
use anyhow::{Result, ensure};
use fast_image_resize::{FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer, images::Image};
use image::{ExtendedColorType, ImageEncoder, ImageReader, codecs::png::PngEncoder};
use std::fs::{self, File};
use std::io::BufWriter;
use std::path::Path;
use std::time::{Duration, Instant};

pub fn run(mut guest: Option<&mut Guest>, output: &Path, inputs: &[&Path]) -> Result<()> {
    ensure!(!inputs.is_empty(), "provide at least one photo");
    fs::create_dir_all(output)?;
    let mut resizer = Resizer::new();
    let mut decode = Duration::ZERO;
    let mut resize = Duration::ZERO;
    let mut encode = Duration::ZERO;
    for (index, input) in inputs.iter().enumerate() {
        let start = Instant::now();
        let pixels = ImageReader::open(input)?
            .with_guessed_format()?
            .decode()?
            .into_rgb8();
        let (width, height) = pixels.dimensions();
        decode += start.elapsed();
        for factor in [2_u32, 4, 8] {
            let start = Instant::now();
            let (w, h) = (width / factor, height / factor);
            ensure!(w > 0 && h > 0, "input is smaller than the thumbnail factor");
            let resized = if let Some(guest) = guest.as_deref_mut() {
                let header: Vec<_> = [width, height, factor]
                    .into_iter()
                    .flat_map(u32::to_le_bytes)
                    .collect();
                guest.array("thumbnail", 1, &[&header, pixels.as_raw()])?
            } else {
                let source = fast_image_resize::images::ImageRef::new(
                    width,
                    height,
                    pixels.as_raw(),
                    PixelType::U8x3,
                )?;
                let mut target = Image::new(w, h, PixelType::U8x3);
                let options = ResizeOptions::new()
                    .resize_alg(ResizeAlg::Convolution(FilterType::Box))
                    .crop(0.0, 0.0, f64::from(w * factor), f64::from(h * factor));
                resizer.resize(&source, &mut target, &options)?;
                target.into_vec()
            };
            resize += start.elapsed();
            ensure!(
                resized.len() == (w as usize) * (h as usize) * 3,
                "unexpected output size"
            );
            let start = Instant::now();
            let path = output.join(format!("{index}-{factor}.png"));
            PngEncoder::new(BufWriter::new(File::create(path)?)).write_image(
                &resized,
                w,
                h,
                ExtendedColorType::Rgb8,
            )?;
            encode += start.elapsed();
        }
    }
    eprintln!(
        "decode_ms={:.3} resize_ms={:.3} encode_ms={:.3}",
        decode.as_secs_f64() * 1000.0,
        resize.as_secs_f64() * 1000.0,
        encode.as_secs_f64() * 1000.0
    );
    Ok(())
}
