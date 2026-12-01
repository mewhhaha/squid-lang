use super::{Base, DeferredRoot, Entry, MAX_OBJECT, Oid, object_hash, rust_header};
use crate::aot::Guest;
use anyhow::{Context, Result, bail, ensure};
use crc32fast::Hasher as Crc;
use sha1::{Digest, Sha1};
use std::io::{ErrorKind, Read};
use zlib_rs::{Inflate, InflateFlush, Status};

struct PackReader<'a> {
    source: &'a mut dyn Read,
    buffer: Vec<u8>,
    first: usize,
    end: usize,
    position: u32,
    digest: Sha1,
}

impl<'a> PackReader<'a> {
    fn new(source: &'a mut dyn Read) -> Self {
        Self {
            source,
            buffer: vec![0; 64 * 1024],
            first: 0,
            end: 0,
            position: 0,
            digest: Sha1::new(),
        }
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

    fn consume(&mut self, count: usize, crc: Option<&mut Crc>) -> Result<()> {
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

    fn checksum(mut self) -> Result<Oid> {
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
    out: &mut [u8],
    crc: &mut Crc,
) -> Result<()> {
    decoder.reset(true);
    loop {
        let input = reader.peek(1)?;
        ensure!(!input.is_empty(), "missing zlib stream");
        let before_in = decoder.total_in();
        let before_out = decoder.total_out() as usize;
        let status = decoder
            .decompress(input, &mut out[before_out..], InflateFlush::NoFlush)
            .map_err(|error| anyhow::anyhow!("invalid compressed object: {error:?}"))?;
        let consumed = (decoder.total_in() - before_in) as usize;
        reader.consume(consumed, Some(crc))?;
        if status == Status::StreamEnd {
            break;
        }
        ensure!(
            decoder.total_out() < out.len() as u64
                && (consumed != 0 || decoder.total_out() != before_out as u64),
            "invalid compressed object"
        );
    }
    ensure!(
        decoder.total_out() + 1 == out.len() as u64,
        "invalid compressed object size"
    );
    Ok(())
}

pub(super) fn read_catalog(
    source: &mut dyn Read,
    guest: Option<&mut Guest>,
    defer_bases: bool,
) -> Result<Option<(Vec<Entry>, Oid)>> {
    let mut reader = PackReader::new(source);
    let header = reader
        .peek(12)?
        .get(..12)
        .context("truncated pack header")?;
    ensure!(
        &header[..4] == b"PACK" && matches!(u32::from_be_bytes(header[4..8].try_into()?), 2 | 3),
        "invalid pack header"
    );
    let count = u32::from_be_bytes(header[8..12].try_into()?) as usize;
    reader.consume(12, None)?;
    let mut entries = Vec::with_capacity(count.min(4096));
    let mut decoder = Inflate::new(true, 15);
    let mut scratch = Vec::new();
    let mut guest_headers = guest.map(|guest| guest.fixed_byte_packets(12));
    for _ in 0..count {
        let start = reader.position;
        let input = reader.peek(12)?;
        let (kind, size, consumed, distance) = if let Some(headers) = &mut guest_headers {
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
        let mut crc = Crc::new();
        reader.consume(consumed, Some(&mut crc))?;
        let base = match kind {
            1..=4 => Base::Full,
            6 => {
                let base = start
                    .checked_sub(distance)
                    .context("invalid base distance")?;
                ensure!(distance != 0 && base >= 12, "invalid base offset");
                Base::Offset(base)
            }
            7 if defer_bases => return Ok(None),
            7 => {
                let input = reader.peek(20)?;
                let base = input.get(..20).context("short base hash")?.try_into()?;
                reader.consume(20, Some(&mut crc))?;
                Base::Ref(base)
            }
            _ => bail!("unsupported object kind {kind}"),
        };
        let payload_start = reader.position;
        let mut payload = Vec::new();
        let deferred = if defer_bases && matches!(base, Base::Full) {
            if scratch.len() <= size {
                scratch.resize(size + 1, 0);
            }
            inflate(
                &mut reader,
                &mut decoder,
                &mut scratch[..size + 1],
                &mut crc,
            )?;
            Some(DeferredRoot {
                start: payload_start,
                compressed_size: reader.position - payload_start,
                hash: object_hash(kind, &scratch[..size]),
            })
        } else {
            // Spare output byte lets zlib consume the stream trailer at exact size.
            payload.resize(size + 1, 0);
            inflate(&mut reader, &mut decoder, &mut payload, &mut crc)?;
            payload.truncate(size);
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
