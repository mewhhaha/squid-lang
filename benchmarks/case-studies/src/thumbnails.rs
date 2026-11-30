use crate::aot::Guest;
use anyhow::{Context, Result, ensure};
use fast_image_resize::{FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer, images::Image};
use image::{ExtendedColorType, ImageEncoder, ImageReader, codecs::png::PngEncoder};
use std::fs::{self, File};
use std::io::BufWriter;
use std::path::Path;
use std::time::{Duration, Instant};

const FACTORS: [u32; 3] = [2, 4, 8];

fn encode(
    output: &Path,
    index: usize,
    factor: u32,
    width: u32,
    height: u32,
    pixels: &[u8],
) -> Result<()> {
    let path = output.join(format!("{index}-{factor}.png"));
    PngEncoder::new(BufWriter::new(File::create(path)?)).write_image(
        pixels,
        width,
        height,
        ExtendedColorType::Rgb8,
    )?;
    Ok(())
}

pub fn run(mut guest: Option<&mut Guest>, output: &Path, inputs: &[&Path]) -> Result<()> {
    ensure!(!inputs.is_empty(), "provide at least one photo");
    fs::create_dir_all(output)?;
    let mut resizer = Resizer::new();
    let mut decode = Duration::ZERO;
    let mut resize = Duration::ZERO;
    let mut encoding = Duration::ZERO;
    for (index, input) in inputs.iter().enumerate() {
        let start = Instant::now();
        let pixels = ImageReader::open(input)?
            .with_guessed_format()?
            .decode()?
            .into_rgb8();
        let (width, height) = pixels.dimensions();
        decode += start.elapsed();
        ensure!(
            width >= 8 && height >= 8,
            "input is smaller than the thumbnail factor"
        );
        if let Some(guest) = guest.as_deref_mut() {
            let start = Instant::now();
            let header = [width.to_le_bytes(), height.to_le_bytes()].concat();
            let encode_time =
                guest.with_array("thumbnails", 1, &[&header, pixels.as_raw()], |batch| {
                    let start = Instant::now();
                    let mut remaining = batch;
                    for factor in FACTORS {
                        let (w, h) = (width / factor, height / factor);
                        let len = (w as usize) * (h as usize) * 3;
                        let (image, rest) = remaining
                            .split_at_checked(len)
                            .context("incomplete thumbnail batch")?;
                        encode(output, index, factor, w, h, image)?;
                        remaining = rest;
                    }
                    ensure!(
                        remaining.is_empty(),
                        "unexpected thumbnail data after the batch"
                    );
                    Ok(start.elapsed())
                })?;
            encoding += encode_time;
            resize += start.elapsed() - encode_time;
        } else {
            for factor in FACTORS {
                let start = Instant::now();
                let (w, h) = (width / factor, height / factor);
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
                resize += start.elapsed();
                let start = Instant::now();
                encode(output, index, factor, w, h, target.buffer())?;
                encoding += start.elapsed();
            }
        }
    }
    eprintln!(
        "decode_ms={:.3} resize_ms={:.3} encode_ms={:.3}",
        decode.as_secs_f64() * 1000.0,
        resize.as_secs_f64() * 1000.0,
        encoding.as_secs_f64() * 1000.0
    );
    Ok(())
}
