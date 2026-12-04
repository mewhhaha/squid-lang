use super::{Base, DeferredRoot, Entry, MAX_OBJECT, Oid, object_hash, object_hasher, rust_header};
use crate::aot::{FixedBytePackets, Guest};
use anyhow::{Context, Result, bail, ensure};
use libdeflate_sys as buffered;
use sha1::{Digest, Sha1};
use std::io::{ErrorKind, Read};
use std::mem::MaybeUninit;
use std::ptr::{NonNull, null_mut};
use zlib_rs::{Inflate, InflateFlush, Status};

#[derive(Default)]
pub(super) struct EntryCrc(u32);

impl EntryCrc {
    fn update(&mut self, input: &[u8]) {
        // The native CRC reads exactly this slice and retains no references.
        self.0 = unsafe { buffered::libdeflate_crc32(self.0, input.as_ptr().cast(), input.len()) };
    }

    pub(super) fn finalize(self) -> u32 {
        self.0
    }
}

pub(super) struct Decoder {
    buffered: Option<NonNull<buffered::libdeflate_decompressor>>,
    streaming: Option<Inflate>,
}

impl Decoder {
    pub(super) fn new() -> Self {
        Self {
            // Allocation failure leaves the streaming path available.
            buffered: NonNull::new(unsafe { buffered::libdeflate_alloc_decompressor() }),
            streaming: None,
        }
    }

    fn complete(&mut self, input: &[u8], output: &mut [MaybeUninit<u8>]) -> Option<usize> {
        let decoder = self.buffered?;
        let mut consumed = 0;
        // The decoder owns its context and may write only into the supplied
        // output slice. Passing no output count requires an exact fit.
        let status = unsafe {
            buffered::libdeflate_zlib_decompress_ex(
                decoder.as_ptr(),
                input.as_ptr().cast(),
                input.len(),
                output.as_mut_ptr().cast(),
                output.len(),
                &mut consumed,
                null_mut(),
            )
        };
        (status == buffered::libdeflate_result_LIBDEFLATE_SUCCESS).then_some(consumed)
    }

    fn streaming(&mut self) -> &mut Inflate {
        let decoder = self.streaming.get_or_insert_with(|| Inflate::new(true, 15));
        decoder.reset(true);
        decoder
    }

    pub(super) fn object(
        &mut self,
        reader: &mut PackReader<'_>,
        output: &mut Vec<u8>,
        size: usize,
        crc: &mut EntryCrc,
    ) -> Result<()> {
        output.clear();
        output.reserve(size + 1);
        self.object_bytes(reader, &mut output.spare_capacity_mut()[..size], crc)?;
        // Either inflater has verified that it initialized exactly size bytes.
        unsafe { output.set_len(size) };
        Ok(())
    }

    pub(super) fn object_into(
        &mut self,
        reader: &mut PackReader<'_>,
        output: &mut [u8],
        crc: &mut EntryCrc,
    ) -> Result<()> {
        // The layout is the same and this borrow is exclusive to the decoder.
        let output =
            unsafe { std::slice::from_raw_parts_mut(output.as_mut_ptr().cast(), output.len()) };
        self.object_bytes(reader, output, crc)
    }

    fn object_bytes(
        &mut self,
        reader: &mut PackReader<'_>,
        output: &mut [MaybeUninit<u8>],
        crc: &mut EntryCrc,
    ) -> Result<()> {
        let input = reader.peek(1)?;
        if let Some(consumed) = self.complete(input, output) {
            return reader.consume(consumed, Some(crc));
        }
        let remaining = input.len();
        // Keep the 64 KiB buffer. For a stream near the end of the window,
        // try its compacted prefix once before setting up the streaming inflater.
        if self.buffered.is_some() && remaining <= 32 * 1024 && output.len() <= 96 * 1024 {
            let extended = reader.peek(remaining + 1)?;
            if extended.len() > remaining
                && let Some(consumed) = self.complete(extended, output)
            {
                return reader.consume(consumed, Some(crc));
            }
        }
        inflate(reader, self.streaming(), output, crc)
    }

    pub(super) fn hash_large_object(
        &mut self,
        reader: &mut PackReader<'_>,
        scratch: &mut Vec<u8>,
        kind: u8,
        size: usize,
        crc: &mut EntryCrc,
    ) -> Result<Oid> {
        scratch.clear();
        scratch.reserve(64 * 1024);
        let chunk = &mut scratch.spare_capacity_mut()[..64 * 1024];
        let decoder = self.streaming();
        let mut hash = object_hasher(kind, size);
        loop {
            let (status, written) = inflate_chunk(reader, decoder, chunk, crc)?;
            ensure!(
                decoder.total_out() <= size as u64,
                "invalid compressed object size"
            );
            // The decoder reports the prefix it initialized in this chunk.
            hash.update(unsafe {
                std::slice::from_raw_parts(chunk.as_ptr().cast::<u8>(), written)
            });
            if status == Status::StreamEnd {
                break;
            }
        }
        ensure!(
            decoder.total_out() == size as u64,
            "invalid compressed object size"
        );
        Ok(hash.finalize().into())
    }

    pub(super) fn base(&mut self, input: &[u8], output: &mut [u8], size: usize) -> Result<()> {
        // The cast preserves the layout of an exclusively borrowed byte slice.
        let spare =
            unsafe { std::slice::from_raw_parts_mut(output[..size].as_mut_ptr().cast(), size) };
        if self.complete(input, spare) == Some(input.len()) {
            return Ok(());
        }
        let decoder = self.streaming();
        let status = decoder
            .decompress(input, output, InflateFlush::Finish)
            .map_err(|error| anyhow::anyhow!("invalid compressed base: {error:?}"))?;
        ensure!(
            status == Status::StreamEnd
                && decoder.total_out() == size as u64
                && decoder.total_in() == input.len() as u64,
            "compressed base changed during indexing"
        );
        Ok(())
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        if let Some(decoder) = self.buffered {
            // This is the unique owner of the allocated native context.
            unsafe { buffered::libdeflate_free_decompressor(decoder.as_ptr()) };
        }
    }
}

pub(super) struct Header {
    pub start: u32,
    pub kind: u8,
    pub size: usize,
    pub base: Base,
    pub crc: EntryCrc,
}

pub(super) struct PackReader<'a> {
    source: &'a mut dyn Read,
    buffer: Vec<u8>,
    first: usize,
    end: usize,
    pub(super) position: u32,
    digest: Sha1,
}

impl<'a> PackReader<'a> {
    pub(super) fn new(source: &'a mut dyn Read) -> Self {
        Self {
            source,
            buffer: vec![0; 64 * 1024],
            first: 0,
            end: 0,
            position: 0,
            digest: Sha1::new(),
        }
    }

    pub(super) fn start(&mut self) -> Result<usize> {
        let header = self.peek(12)?.get(..12).context("truncated pack header")?;
        ensure!(
            &header[..4] == b"PACK"
                && matches!(u32::from_be_bytes(header[4..8].try_into()?), 2 | 3),
            "invalid pack header"
        );
        let count = u32::from_be_bytes(header[8..12].try_into()?) as usize;
        self.consume(12, None)?;
        Ok(count)
    }

    pub(super) fn entry(
        &mut self,
        guest: Option<&mut FixedBytePackets<'_>>,
        allow_refs: bool,
    ) -> Result<Option<Header>> {
        let start = self.position;
        let input = self.peek(12)?;
        let (kind, size, consumed, distance) = if let Some(headers) = guest {
            let header = headers.call::<10>("header", &input[..input.len().min(12)])?;
            (
                header[0],
                u32::from_le_bytes(header[2..6].try_into()?) as usize,
                header[1] as usize,
                u32::from_le_bytes(header[6..10].try_into()?),
            )
        } else {
            rust_header(input)?
        };
        ensure!(
            size <= MAX_OBJECT,
            "pack entry exceeds 32 MiB case-study limit"
        );
        let mut crc = EntryCrc::default();
        self.consume(consumed, Some(&mut crc))?;
        let base = match kind {
            1..=4 => Base::Full,
            6 => {
                let base = start
                    .checked_sub(distance)
                    .context("invalid base distance")?;
                ensure!(distance != 0 && base >= 12, "invalid base offset");
                Base::Offset(base)
            }
            7 if !allow_refs => return Ok(None),
            7 => {
                let input = self.peek(20)?;
                let base = input.get(..20).context("short base hash")?.try_into()?;
                self.consume(20, Some(&mut crc))?;
                Base::Ref(base)
            }
            _ => bail!("unsupported object kind {kind}"),
        };
        Ok(Some(Header {
            start,
            kind,
            size,
            base,
            crc,
        }))
    }

    fn peek(&mut self, minimum: usize) -> Result<&[u8]> {
        if self.end - self.first < minimum {
            self.digest.update(&self.buffer[..self.first]);
            self.buffer.copy_within(self.first..self.end, 0);
            self.end -= self.first;
            self.first = 0;
            while self.end < minimum {
                match self.source.read(&mut self.buffer[self.end..]) {
                    Ok(0) => break,
                    Ok(count) => self.end += count,
                    Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                    Err(error) => return Err(error.into()),
                }
            }
        }
        Ok(&self.buffer[self.first..self.end])
    }

    fn consume(&mut self, count: usize, crc: Option<&mut EntryCrc>) -> Result<()> {
        self.position = self
            .position
            .checked_add(count.try_into()?)
            .context("pack size exceeds supported range")?;
        if let Some(crc) = crc {
            crc.update(&self.buffer[self.first..self.first + count]);
        }
        self.first += count;
        Ok(())
    }

    pub(super) fn checksum(mut self) -> Result<Oid> {
        let footer: Oid = self
            .peek(21)?
            .try_into()
            .context("invalid pack trailer length")?;
        self.digest.update(&self.buffer[..self.first]);
        ensure!(
            Oid::from(self.digest.finalize()) == footer,
            "pack checksum mismatch"
        );
        Ok(footer)
    }
}

fn inflate(
    reader: &mut PackReader<'_>,
    decoder: &mut Inflate,
    out: &mut [MaybeUninit<u8>],
    crc: &mut EntryCrc,
) -> Result<()> {
    let mut trailer = [MaybeUninit::uninit()];
    loop {
        let before_out = decoder.total_out() as usize;
        // The decoder may still need room to consume the trailer after
        // filling the entire object. Output into this byte signals bad size.
        let target = if before_out == out.len() {
            &mut trailer[..]
        } else {
            &mut out[before_out..]
        };
        let (status, _) = inflate_chunk(reader, decoder, target, crc)?;
        ensure!(
            decoder.total_out() <= out.len() as u64,
            "invalid compressed object size"
        );
        if status == Status::StreamEnd {
            break;
        }
    }
    ensure!(
        decoder.total_out() == out.len() as u64,
        "invalid compressed object size"
    );
    Ok(())
}

fn inflate_chunk(
    reader: &mut PackReader<'_>,
    decoder: &mut Inflate,
    output: &mut [MaybeUninit<u8>],
    crc: &mut EntryCrc,
) -> Result<(Status, usize)> {
    let input = reader.peek(1)?;
    ensure!(!input.is_empty(), "missing zlib stream");
    let before_in = decoder.total_in();
    let before_out = decoder.total_out();
    let status = decoder
        .decompress_uninit(input, output, InflateFlush::NoFlush)
        .map_err(|error| anyhow::anyhow!("invalid compressed object: {error:?}"))?;
    let consumed = (decoder.total_in() - before_in) as usize;
    let written = (decoder.total_out() - before_out) as usize;
    reader.consume(consumed, Some(crc))?;
    ensure!(
        status == Status::StreamEnd || consumed != 0 || written != 0,
        "invalid compressed object"
    );
    Ok((status, written))
}

pub(super) fn read_catalog(
    source: &mut dyn Read,
    guest: Option<&mut Guest>,
    defer_bases: bool,
) -> Result<Option<(Vec<Entry>, Oid)>> {
    let mut reader = PackReader::new(source);
    let count = reader.start()?;
    let mut entries = Vec::with_capacity(count.min(4096));
    let mut decoder = Decoder::new();
    let mut scratch = Vec::new();
    let mut guest_headers = guest.map(|guest| guest.fixed_byte_packets(12));
    for _ in 0..count {
        let Some(Header {
            start,
            kind,
            size,
            base,
            mut crc,
        }) = reader.entry(guest_headers.as_mut(), !defer_bases)?
        else {
            return Ok(None);
        };
        let payload_start = reader.position;
        let mut payload = Vec::new();
        let deferred = if defer_bases && matches!(base, Base::Full) {
            decoder.object(&mut reader, &mut scratch, size, &mut crc)?;
            Some(DeferredRoot {
                start: payload_start,
                compressed_size: reader.position - payload_start,
                hash: object_hash(kind, &scratch[..size]),
            })
        } else {
            decoder.object(&mut reader, &mut payload, size, &mut crc)?;
            None
        };
        entries.push(Entry {
            start,
            crc: crc.finalize(),
            kind,
            base,
            size,
            payload,
            deferred,
        });
    }
    let hash = reader.checksum()?;
    Ok(Some((entries, hash)))
}
