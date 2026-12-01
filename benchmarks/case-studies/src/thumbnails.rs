use crate::aot::Guest;
use anyhow::{Context, Result, ensure};
use fast_image_resize::{FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer, images::Image};
use image::{
    ExtendedColorType, ImageEncoder, ImageFormat, ImageReader, RgbImage, codecs::png::PngEncoder,
};
use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Seek};
use std::path::Path;
use std::time::{Duration, Instant};

const FACTORS: [u32; 3] = [2, 4, 8];
const BATCH_ROWS: u32 = 32;

struct PngRows<'a> {
    reader: png::Reader<&'a mut BufReader<File>>,
    rgba: bool,
}

impl<'a> PngRows<'a> {
    fn open(input: &'a mut BufReader<File>) -> Result<Option<Self>> {
        let limit = image::Limits::default().max_alloc.unwrap_or(u64::MAX);
        let bytes = usize::try_from(limit).unwrap_or(usize::MAX);
        let mut decoder = png::Decoder::new_with_limits(input, png::Limits { bytes });
        decoder.set_transformations(png::Transformations::EXPAND);
        decoder.set_ignore_text_chunk(false);
        let reader = decoder.read_info()?;
        let info = reader.info();
        if info.interlaced
            || info.animation_control.is_some()
            || reader.output_buffer_size().is_none_or(|size| size > bytes)
        {
            return Ok(None);
        }
        let rgba = match reader.output_color_type() {
            (png::ColorType::Rgb, png::BitDepth::Eight) => false,
            (png::ColorType::Rgba, png::BitDepth::Eight) => true,
            _ => return Ok(None),
        };
        Ok(Some(Self { reader, rgba }))
    }

    fn dimensions(&self) -> (u32, u32) {
        let info = self.reader.info();
        (info.width, info.height)
    }

    fn read_rgb(&mut self, output: &mut [u8]) -> Result<()> {
        let stride = self.reader.info().width as usize * 3;
        for row in output.chunks_exact_mut(stride) {
            if self.rgba {
                let source = self.reader.next_row()?.context("incomplete PNG input")?;
                let (rgba, _) = source.data().as_chunks::<4>();
                for (pixel, rgb) in rgba.iter().zip(row.as_chunks_mut::<3>().0) {
                    *rgb = [pixel[0], pixel[1], pixel[2]];
                }
            } else {
                self.reader.read_row(row)?.context("incomplete PNG input")?;
            }
        }
        Ok(())
    }

    fn finish(&mut self) -> Result<()> {
        ensure!(
            self.reader.next_row()?.is_none(),
            "unexpected extra PNG rows"
        );
        Ok(())
    }
}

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

fn visit_batch(
    mut pixels: &[u8],
    width: u32,
    height: u32,
    mut visit: impl FnMut(usize, u32, u32, u32, &[u8]) -> Result<()>,
) -> Result<()> {
    for (index, factor) in FACTORS.into_iter().enumerate() {
        let (w, h) = (width / factor, height / factor);
        let length = w as usize * h as usize * 3;
        let (image, rest) = pixels
            .split_at_checked(length)
            .context("incomplete thumbnail batch")?;
        visit(index, factor, w, h, image)?;
        pixels = rest;
    }
    ensure!(
        pixels.is_empty(),
        "unexpected thumbnail data after the batch"
    );
    Ok(())
}

fn resize_rows(guest: &mut Guest, rows: &mut PngRows<'_>) -> Result<([Vec<u8>; 3], Duration)> {
    let (width, height) = rows.dimensions();
    ensure!(width <= 16384 && height <= 16384, "invalid RGB8 payload");
    let stride = width as usize * 3;
    let mut images = FACTORS.map(|factor| {
        Vec::with_capacity((width / factor) as usize * (height / factor) as usize * 3)
    });
    let mut y = 0;
    let mut decode = Duration::ZERO;
    while y < height {
        // Every interior cut is a multiple of all three factors. Keep a
        // short remainder with the final batch so even its 8× result exists.
        let remaining = height - y;
        let count = if remaining < BATCH_ROWS + FACTORS[2] {
            remaining
        } else {
            BATCH_ROWS
        };
        guest.with_array_input(
            "thumbnails",
            1,
            8 + count as usize * stride,
            |packet| {
                let start = Instant::now();
                packet[..4].copy_from_slice(&width.to_le_bytes());
                packet[4..8].copy_from_slice(&count.to_le_bytes());
                rows.read_rgb(&mut packet[8..])?;
                decode += start.elapsed();
                Ok(())
            },
            |batch| {
                visit_batch(batch, width, count, |index, _, _, _, image| {
                    images[index].extend_from_slice(image);
                    Ok(())
                })
            },
        )?;
        y += count;
    }
    let start = Instant::now();
    rows.finish()?;
    Ok((images, decode + start.elapsed()))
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
        let reader = ImageReader::open(input)?.with_guessed_format()?;
        let pixels = if reader.format() == Some(ImageFormat::Png) {
            let mut input = reader.into_inner();
            let png = PngRows::open(&mut input)?;
            if let Some(mut rows) = png {
                let (width, height) = rows.dimensions();
                ensure!(
                    width >= 8 && height >= 8,
                    "input is smaller than the thumbnail factor"
                );
                if let Some(guest) = guest.as_deref_mut() {
                    decode += start.elapsed();
                    let start = Instant::now();
                    let (images, decode_rows) = resize_rows(guest, &mut rows)?;
                    resize += start.elapsed() - decode_rows;
                    decode += decode_rows;
                    let start = Instant::now();
                    for (factor, buffer) in FACTORS.into_iter().zip(images) {
                        encode(
                            output,
                            index,
                            factor,
                            width / factor,
                            height / factor,
                            &buffer,
                        )?;
                    }
                    encoding += start.elapsed();
                    continue;
                }
                let mut pixels = RgbImage::new(width, height);
                rows.read_rgb(pixels.as_mut())?;
                rows.finish()?;
                pixels
            } else {
                input.rewind()?;
                ImageReader::with_format(input, ImageFormat::Png)
                    .decode()?
                    .into_rgb8()
            }
        } else {
            reader.decode()?.into_rgb8()
        };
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
                    visit_batch(batch, width, height, |_, factor, w, h, image| {
                        encode(output, index, factor, w, h, image)
                    })?;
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
