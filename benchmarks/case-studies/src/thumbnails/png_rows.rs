use anyhow::{Result, ensure};
use fdeflate::{Compressor, StoredOnlyCompressor};
use std::fs::File;
use std::io::{self, BufWriter, Seek, SeekFrom, Write};
use std::path::Path;
use tempfile::NamedTempFile;

pub(super) struct Encoder {
    width: u32,
    height: u32,
    rows: u32,
    previous: Vec<u8>,
    best: Vec<u8>,
    trial: Vec<u8>,
    compressor: Compressor<BufWriter<Idat>>,
    filters: [RowFilter; 4],
}

pub(super) struct Encoded {
    width: u32,
    height: u32,
    idat: Idat,
}

impl Encoder {
    pub(super) fn new(output: &Path, width: u32, height: u32) -> Result<Self> {
        let stride = width as usize * 3;
        Ok(Self {
            width,
            height,
            rows: 0,
            previous: vec![0; stride],
            best: vec![0; stride + 1],
            trial: vec![0; stride + 1],
            compressor: Compressor::new(BufWriter::with_capacity(
                32 * 1024,
                Idat::new(output, width, height)?,
            ))?,
            filters: select_filters(),
        })
    }

    pub(super) fn push(&mut self, data: &[u8]) -> Result<()> {
        let stride = self.previous.len();
        let rows = data.chunks_exact(stride);
        ensure!(rows.remainder().is_empty(), "partial RGB row");
        ensure!(
            rows.len() <= (self.height - self.rows) as usize,
            "too many RGB rows"
        );
        let last = rows.clone().next_back();
        let preceding = std::iter::once(self.previous.as_slice()).chain(rows.clone());
        for (row, previous) in rows.zip(preceding) {
            let [sub, up, average, paeth] = self.filters;
            // SAFETY: select_filters checks the target feature of each entry.
            let mut score = unsafe { up(previous, row, &mut self.best) };
            // Match Adaptive filtering's tie order and its first-zero shortcut.
            for filter in [sub, average, paeth] {
                if score == 0 {
                    break;
                }
                // SAFETY: same runtime dispatch as the initial filter.
                let other = unsafe { filter(previous, row, &mut self.trial) };
                if other <= score {
                    score = other;
                    std::mem::swap(&mut self.trial, &mut self.best);
                }
            }
            self.compressor.write_data(&self.best)?;
            self.rows += 1;
        }
        if let Some(last) = last {
            // Only the last line has to outlive the borrowed band.
            self.previous.copy_from_slice(last);
        }
        Ok(())
    }

    pub(super) fn finish(self) -> Result<Encoded> {
        ensure!(self.rows == self.height, "wrong number of RGB rows");
        Ok(Encoded {
            width: self.width,
            height: self.height,
            idat: self
                .compressor
                .finish()?
                .into_inner()
                .map_err(|error| error.into_error())?
                .finish()?,
        })
    }
}

impl Encoded {
    pub(super) fn write(self, destination: &Path) -> Result<()> {
        let row_bytes = self.width as usize * 3 + 1;
        let stored_bytes =
            StoredOnlyCompressor::<()>::compressed_size(row_bytes * self.height as usize);
        if self.idat.bytes as usize > stored_bytes {
            // Decode only the staged thumbnail when the pinned whole-image
            // policy would choose stored blocks. The source has already been
            // decoded and resized.
            let input = std::io::BufReader::new(self.idat.file.reopen()?);
            let pixels = image::ImageReader::with_format(input, image::ImageFormat::Png)
                .decode()?
                .into_rgb8();
            let mut encoder = png::Encoder::new(
                BufWriter::new(File::create(destination)?),
                self.width,
                self.height,
            );
            encoder.set_color(png::ColorType::Rgb);
            encoder.set_compression(png::Compression::NoCompression);
            let mut writer = encoder.write_header()?;
            writer.write_image_data(pixels.as_raw())?;
            writer.finish()?;
            return Ok(());
        }
        let error = match self.idat.file.persist_noclobber(destination) {
            Ok(_) => return Ok(()),
            Err(error) if error.error.kind() == io::ErrorKind::AlreadyExists => error,
            Err(error) => return Err(error.error.into()),
        };
        let mut source = error.file;
        source.seek(SeekFrom::Start(0))?;
        let mut writer = BufWriter::new(File::create(destination)?);
        io::copy(&mut source, &mut writer)?;
        writer.flush()?;
        Ok(())
    }
}

struct Idat {
    file: NamedTempFile,
    length_offset: u64,
    bytes: u32,
    crc: crc32fast::Hasher,
    error: Option<io::Error>,
}

fn write_chunk(file: &mut File, kind: &[u8; 4], bytes: &[u8]) -> io::Result<()> {
    let mut crc = crc32fast::Hasher::new();
    crc.update(kind);
    crc.update(bytes);
    file.write_all(&(bytes.len() as u32).to_be_bytes())?;
    file.write_all(kind)?;
    file.write_all(bytes)?;
    file.write_all(&crc.finalize().to_be_bytes())
}

impl Idat {
    fn new(output: &Path, width: u32, height: u32) -> Result<Self> {
        let mut builder = tempfile::Builder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            builder.permissions(std::fs::Permissions::from_mode(0o666));
        }
        let mut file = builder.tempfile_in(output)?;
        file.write_all(b"\x89PNG\r\n\x1a\n")?;
        let mut header = [0; 13];
        header[0..4].copy_from_slice(&width.to_be_bytes());
        header[4..8].copy_from_slice(&height.to_be_bytes());
        header[8] = 8; // Eight bits per sample.
        header[9] = png::ColorType::Rgb as u8;
        write_chunk(file.as_file_mut(), b"IHDR", &header)?;
        let length_offset = file.stream_position()?;
        file.write_all(b"\0\0\0\0IDAT")?;
        let mut crc = crc32fast::Hasher::new();
        crc.update(b"IDAT");
        Ok(Self {
            file,
            length_offset,
            bytes: 0,
            crc,
            error: None,
        })
    }

    fn finish(mut self) -> Result<Self> {
        if let Some(error) = self.error.take() {
            return Err(error.into());
        }
        let crc = std::mem::take(&mut self.crc).finalize();
        self.file.write_all(&crc.to_be_bytes())?;
        write_chunk(self.file.as_file_mut(), b"IEND", &[])?;
        self.file.seek(SeekFrom::Start(self.length_offset))?;
        self.file.write_all(&self.bytes.to_be_bytes())?;
        self.file.flush()?;
        Ok(self)
    }

    fn append(&mut self, data: &[u8]) -> io::Result<()> {
        let count = u32::try_from(data.len()).map_err(io::Error::other)?;
        let new_size = self
            .bytes
            .checked_add(count)
            .filter(|n| *n <= i32::MAX as u32)
            .ok_or_else(|| io::Error::other("PNG compressed data exceeds one chunk"))?;
        self.file.write_all(data)?;
        self.crc.update(data);
        self.bytes = new_size;
        Ok(())
    }
}

// fdeflate unwraps some of its writes. The sink reports the first error
// after finishing compression and keeps accepting bytes in the meantime.
impl Write for Idat {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.error.is_none() {
            self.error = self.append(data).err();
        }
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn score_byte(out: &mut u8, value: u8, predictor: u8) -> u32 {
    let diff = value.wrapping_sub(predictor);
    *out = diff;
    u32::from((diff as i8).unsigned_abs())
}

fn filtered<const FILTER: u8>(previous: &[u8], row: &[u8], output: &mut [u8]) -> u32 {
    let (header, bytes) = output.split_first_mut().expect("filter byte");
    *header = FILTER;
    let mut score = 0;
    for i in 0..3 {
        score += filtered_byte::<FILTER>(&mut bytes[i], row[i], 0, previous[i], 0);
    }
    for i in 3..row.len() {
        score += filtered_byte::<FILTER>(
            &mut bytes[i],
            row[i],
            row[i - 3],
            previous[i],
            previous[i - 3],
        );
    }
    score
}

fn paeth(left: u8, above: u8, upper_left: u8) -> u8 {
    // The FPNGE formulation keeps Paeth's distances in byte lanes. The
    // diagonal can win only when the other predictors straddle it.
    let left_error = above.abs_diff(upper_left);
    let above_error = left.abs_diff(upper_left);
    let straddles = (left < upper_left) == (upper_left < above);
    let diagonal_error = if straddles {
        left_error.abs_diff(above_error)
    } else {
        u8::MAX
    };
    if left_error <= above_error && left_error <= diagonal_error {
        left
    } else if above_error <= diagonal_error {
        above
    } else {
        upper_left
    }
}

#[inline]
fn filtered_byte<const FILTER: u8>(
    out: &mut u8,
    current: u8,
    left: u8,
    above: u8,
    corner: u8,
) -> u32 {
    let predictor = match FILTER {
        1 => left,
        2 => above,
        3 => (left & above) + ((left ^ above) >> 1),
        _ => paeth(left, above, corner),
    };
    score_byte(out, current, predictor)
}

type RowFilter = unsafe fn(&[u8], &[u8], &mut [u8]) -> u32;

fn select_filters() -> [RowFilter; 4] {
    #[cfg(target_arch = "x86_64")]
    if std::arch::is_x86_feature_detected!("avx2") {
        return [
            filter_avx2::<1>,
            filter_avx2::<2>,
            filter_avx2::<3>,
            filter_avx2::<4>,
        ];
    }
    [filtered::<1>, filtered::<2>, filtered::<3>, filtered::<4>]
}
#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx2")]
fn filter_avx2<const FILTER: u8>(previous: &[u8], row: &[u8], output: &mut [u8]) -> u32 {
    use std::arch::x86_64::*;

    let stride = row.len();
    let (header, bytes) = output.split_first_mut().expect("filter byte");
    assert_eq!(previous.len(), stride);
    assert_eq!(bytes.len(), stride);
    *header = FILTER;
    let mut score = 0;
    for i in 0..3 {
        score += filtered_byte::<FILTER>(&mut bytes[i], row[i], 0, previous[i], 0);
    }
    let mut at = 3;
    let zero = _mm256_setzero_si256();
    let mut lane_sums = zero;
    while at + 32 <= stride {
        // SAFETY: at starts one RGB pixel in and at + 32 is within each row.
        unsafe {
            let current = _mm256_loadu_si256(row.as_ptr().add(at).cast());
            let left = _mm256_loadu_si256(row.as_ptr().add(at - 3).cast());
            let above = _mm256_loadu_si256(previous.as_ptr().add(at).cast());
            let predictor = match FILTER {
                1 => left,
                2 => above,
                3 => {
                    let rounded = _mm256_avg_epu8(left, above);
                    let odd = _mm256_and_si256(_mm256_xor_si256(left, above), _mm256_set1_epi8(1));
                    _mm256_sub_epi8(rounded, odd)
                }
                _ => {
                    let corner = _mm256_loadu_si256(previous.as_ptr().add(at - 3).cast());
                    paeth_avx2(left, above, corner)
                }
            };
            let differences = _mm256_sub_epi8(current, predictor);
            _mm256_storeu_si256(bytes.as_mut_ptr().add(at).cast(), differences);
            let abs = _mm256_abs_epi8(differences);
            lane_sums = _mm256_add_epi64(lane_sums, _mm256_sad_epu8(abs, zero));
        }
        at += 32;
    }
    score += (_mm256_extract_epi64::<0>(lane_sums)
        + _mm256_extract_epi64::<1>(lane_sums)
        + _mm256_extract_epi64::<2>(lane_sums)
        + _mm256_extract_epi64::<3>(lane_sums)) as u32;
    for i in at..stride {
        score += filtered_byte::<FILTER>(
            &mut bytes[i],
            row[i],
            row[i - 3],
            previous[i],
            previous[i - 3],
        );
    }
    score
}

#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx2")]
fn paeth_avx2(
    left: std::arch::x86_64::__m256i,
    above: std::arch::x86_64::__m256i,
    corner: std::arch::x86_64::__m256i,
) -> std::arch::x86_64::__m256i {
    use std::arch::x86_64::*;

    let abs_diff = |a, b| _mm256_sub_epi8(_mm256_max_epu8(a, b), _mm256_min_epu8(a, b));
    let a = abs_diff(above, corner);
    let b = abs_diff(left, corner);
    let c = abs_diff(a, b);
    let sign = _mm256_set1_epi8(i8::MIN);
    let pivot = _mm256_xor_si256(corner, sign);
    let a_below = _mm256_cmpgt_epi8(pivot, _mm256_xor_si256(left, sign));
    let b_above = _mm256_cmpgt_epi8(_mm256_xor_si256(above, sign), pivot);
    let straddles = _mm256_cmpeq_epi8(a_below, b_above);
    let c = _mm256_blendv_epi8(_mm256_set1_epi8(-1), c, straddles);
    let minimum = _mm256_min_epu8(_mm256_min_epu8(a, b), c);
    let choose_above = _mm256_cmpeq_epi8(b, minimum);
    let choose_left = _mm256_cmpeq_epi8(a, minimum);
    let either = _mm256_blendv_epi8(corner, above, choose_above);
    _mm256_blendv_epi8(either, left, choose_left)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reference(left: u8, above: u8, corner: u8) -> u8 {
        let prediction = i16::from(left) + i16::from(above) - i16::from(corner);
        [left, above, corner]
            .into_iter()
            .min_by_key(|&byte| (prediction - i16::from(byte)).abs())
            .unwrap()
    }

    #[test]
    fn paeth_preserves_every_byte_predictor_and_tie() {
        for left in 0..=u8::MAX {
            for corner in 0..=u8::MAX {
                for above in 0..=u8::MAX {
                    assert_eq!(paeth(left, above, corner), reference(left, above, corner));
                }
            }
        }
        #[cfg(target_arch = "x86_64")]
        if std::arch::is_x86_feature_detected!("avx2") {
            // SAFETY: this test runs the vector oracle only with AVX2 available.
            unsafe { compare_avx2() };
        }
    }

    #[cfg(target_arch = "x86_64")]
    #[target_feature(enable = "avx2")]
    fn compare_avx2() {
        use std::arch::x86_64::*;

        for left in 0..=u8::MAX {
            for corner in 0..=u8::MAX {
                for start in (0..=u8::MAX).step_by(32) {
                    let above: [u8; 32] = std::array::from_fn(|i| start + i as u8);
                    let mut result = [0; 32];
                    // SAFETY: each load and store touches exactly 32 array bytes.
                    unsafe {
                        let predicted = paeth_avx2(
                            _mm256_set1_epi8(left as i8),
                            _mm256_loadu_si256(above.as_ptr().cast()),
                            _mm256_set1_epi8(corner as i8),
                        );
                        _mm256_storeu_si256(result.as_mut_ptr().cast(), predicted);
                    }
                    assert_eq!(result, above.map(|byte| reference(left, byte, corner)));
                }
            }
        }
    }
}
