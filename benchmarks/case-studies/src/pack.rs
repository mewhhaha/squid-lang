use crate::aot::Guest;
use anyhow::{Context, Result, bail, ensure};
use sha1::{Digest, Sha1};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::time::Instant;
use zlib_rs::{Inflate, InflateFlush, Status};

type Oid = [u8; 20];
type IndexRow = (Oid, u32, u32);
const MAX_OBJECT: usize = 32 * 1024 * 1024;
const MAX_TREE_PACKET: usize = 2 * MAX_OBJECT;

#[derive(Clone, Copy)]
enum Base {
    Full,
    Offset(u32),
    Ref(Oid),
}

struct Entry {
    start: u32,
    crc: u32,
    kind: u8,
    base: Base,
    payload: Vec<u8>,
}

struct Object {
    kind: u8,
    base_bytes: Option<Vec<u8>>,
    hash: Oid,
}

fn object_hash(kind: u8, bytes: &[u8]) -> Oid {
    let name = match kind {
        1 => "commit",
        2 => "tree",
        3 => "blob",
        4 => "tag",
        _ => unreachable!(),
    };
    let mut hash = Sha1::new();
    hash.update(format!("{name} {}\0", bytes.len()).as_bytes());
    hash.update(bytes);
    hash.finalize().into()
}

fn make_object(
    kind: u8,
    bytes: Cow<'_, [u8]>,
    needed_by_offset: bool,
    ref_bases: &HashSet<Oid>,
) -> Object {
    let hash = object_hash(kind, &bytes);
    let base_bytes = (needed_by_offset || ref_bases.contains(&hash)).then(|| bytes.into_owned());
    Object {
        kind,
        base_bytes,
        hash,
    }
}

fn next(input: &[u8], at: &mut usize) -> Result<u8> {
    let value = *input.get(*at).context("truncated pack entry")?;
    *at += 1;
    Ok(value)
}

fn rust_header(input: &[u8]) -> Result<(u8, usize, usize, u32)> {
    let mut at = 0;
    let first = next(input, &mut at)?;
    let kind = (first >> 4) & 7;
    let mut size = usize::from(first & 15);
    let mut byte = first;
    let mut shift = 4;
    while byte >= 128 {
        byte = next(input, &mut at)?;
        ensure!(
            shift < 32 && usize::from(byte & 127) <= u32::MAX as usize >> shift,
            "object size overflows"
        );
        size |= usize::from(byte & 127) << shift;
        shift += 7;
    }
    let mut distance = 0_u32;
    if kind == 6 {
        byte = next(input, &mut at)?;
        distance = u32::from(byte & 127);
        while byte >= 128 {
            byte = next(input, &mut at)?;
            ensure!(distance < 0x1ffffff, "pack offset overflows");
            distance = ((distance + 1) << 7) | u32::from(byte & 127);
        }
    }
    Ok((kind, size, at, distance))
}

fn read_entries(pack: &[u8], guest: Option<&mut Guest>) -> Result<(Vec<Entry>, Oid)> {
    ensure!(
        pack.len() >= 32 && &pack[..4] == b"PACK",
        "invalid pack signature"
    );
    ensure!(
        matches!(u32::from_be_bytes(pack[4..8].try_into()?), 2 | 3),
        "unsupported pack version"
    );
    let count = u32::from_be_bytes(pack[8..12].try_into()?) as usize;
    let end = pack.len() - 20;
    ensure!(
        count <= end && end <= u32::MAX as usize,
        "pack size exceeds supported range"
    );
    let expected: Oid = pack[end..].try_into()?;
    ensure!(
        Oid::from(Sha1::digest(&pack[..end])) == expected,
        "pack checksum mismatch"
    );
    let mut entries = Vec::with_capacity(count);
    let mut at = 12;
    let mut decoder = Inflate::new(true, 15);
    let mut guest_headers = guest.map(|guest| guest.fixed_byte_packets(12));
    for _ in 0..count {
        let start = at;
        let input = pack.get(start..end).context("pack entries exceed file")?;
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
        at += consumed;
        let base = match kind {
            1..=4 => Base::Full,
            6 => {
                let base = (start as u32)
                    .checked_sub(distance)
                    .context("invalid base distance")?;
                ensure!(distance != 0 && base >= 12, "invalid base offset");
                Base::Offset(base)
            }
            7 => {
                let base = pack
                    .get(at..at + 20)
                    .context("short base hash")?
                    .try_into()?;
                at += 20;
                Base::Ref(base)
            }
            _ => bail!("unsupported object kind {kind}"),
        };
        decoder.reset(true);
        // A spare byte lets the inflater consume its trailer even when the
        // declared object fills the intended output exactly.
        let mut payload = vec![0; size + 1];
        let input = pack.get(at..end).context("missing zlib stream")?;
        let status = decoder
            .decompress(input, &mut payload, InflateFlush::Finish)
            .map_err(|error| anyhow::anyhow!("invalid compressed object: {error:?}"))?;
        ensure!(
            status == Status::StreamEnd && decoder.total_out() == size as u64,
            "invalid compressed object"
        );
        payload.truncate(size);
        at += decoder.total_in() as usize;
        entries.push(Entry {
            start: start as u32,
            kind,
            base,
            payload,
            crc: crc32fast::hash(&pack[start..at]),
        });
    }
    ensure!(at == end, "unexpected trailing pack bytes");
    Ok((entries, expected))
}

fn delta_size(input: &[u8], at: &mut usize) -> Result<usize> {
    let mut value = 0;
    for shift in (0..35).step_by(7) {
        let byte = next(input, at)?;
        ensure!(shift < 28 || byte <= 15, "delta size overflows");
        value |= usize::from(byte & 127) << shift;
        if byte < 128 {
            return Ok(value);
        }
    }
    bail!("delta size overflows")
}

fn delta_header(delta: &[u8], base_len: usize) -> Result<(usize, usize)> {
    let mut at = 0;
    ensure!(
        delta_size(delta, &mut at)? == base_len,
        "delta base size differs"
    );
    let size = delta_size(delta, &mut at)?;
    ensure!(
        size <= MAX_OBJECT,
        "delta output exceeds 32 MiB case-study limit"
    );
    Ok((at, size))
}

fn replay_delta(
    base: &[u8],
    delta: &[u8],
    mut at: usize,
    size: usize,
    mut append: impl FnMut(&[u8]),
) -> Result<()> {
    let mut written = 0;
    while at < delta.len() {
        let cmd = next(delta, &mut at)?;
        if cmd >= 128 {
            let mut range = [0_usize; 2];
            for (i, dst) in range.iter_mut().enumerate() {
                let (begin, end) = if i == 0 { (0, 4) } else { (4, 7) };
                for bit in begin..end {
                    if (cmd >> bit) & 1 != 0 {
                        *dst |= usize::from(next(delta, &mut at)?) << (8 * (bit - begin));
                    }
                }
            }
            let [start, count] = range;
            let count = if count == 0 { 65536 } else { count };
            ensure!(count <= size - written, "delta output exceeds size");
            append(
                base.get(start..start + count)
                    .context("delta copy exceeds base")?,
            );
            written += count;
        } else {
            let count = usize::from(cmd);
            ensure!(
                count != 0 && count <= size - written,
                "invalid delta insert"
            );
            append(
                delta
                    .get(at..at + count)
                    .context("truncated delta insert")?,
            );
            at += count;
            written += count;
        }
    }
    ensure!(written == size, "delta output size differs");
    Ok(())
}

fn rust_delta(base: &[u8], delta: &[u8]) -> Result<Vec<u8>> {
    let (at, size) = delta_header(delta, base.len())?;
    let mut output = Vec::with_capacity(size);
    replay_delta(base, delta, at, size, |bytes| {
        output.extend_from_slice(bytes)
    })?;
    Ok(output)
}

fn resolve(entries: &mut [Entry], mut guest: Option<&mut Guest>) -> Result<Vec<IndexRow>> {
    let offsets: HashMap<_, _> = entries
        .iter()
        .enumerate()
        .map(|(i, e)| (e.start, i))
        .collect();
    let mut needed_by_offset = vec![false; entries.len()];
    let mut ref_bases = HashSet::new();
    for entry in entries.iter() {
        match entry.base {
            Base::Offset(offset) => {
                let &index = offsets.get(&offset).context("missing base offset")?;
                needed_by_offset[index] = true;
            }
            Base::Ref(oid) => {
                ref_bases.insert(oid);
            }
            Base::Full => {}
        }
    }
    let mut hashes = HashMap::with_capacity(ref_bases.len());
    let mut resolved: Vec<Option<Object>> = (0..entries.len()).map(|_| None).collect();
    let mut remaining = entries.len();
    while remaining > 0 {
        let before = remaining;
        for (index, entry) in entries.iter_mut().enumerate() {
            if resolved[index].is_some() {
                continue;
            }
            let keep_by_offset = needed_by_offset[index];
            let next = match entry.base {
                Base::Full => make_object(
                    entry.kind,
                    Cow::Owned(std::mem::take(&mut entry.payload)),
                    keep_by_offset,
                    &ref_bases,
                ),
                base => {
                    let parent = match base {
                        Base::Offset(offset) => offsets.get(&offset),
                        Base::Ref(oid) => hashes.get(&oid),
                        Base::Full => unreachable!(),
                    };
                    let Some(object) = parent.and_then(|&i| resolved[i].as_ref()) else {
                        continue;
                    };
                    let base = object.base_bytes.as_ref().context("missing base object")?;
                    let next = if let Some(guest) = guest.as_deref_mut() {
                        let length = (base.len() as u32).to_le_bytes();
                        guest.with_array("delta", 1, &[&length, base, &entry.payload], |bytes| {
                            Ok(make_object(
                                object.kind,
                                Cow::Borrowed(bytes),
                                keep_by_offset,
                                &ref_bases,
                            ))
                        })?
                    } else {
                        make_object(
                            object.kind,
                            Cow::Owned(rust_delta(base, &entry.payload)?),
                            keep_by_offset,
                            &ref_bases,
                        )
                    };
                    entry.payload = Vec::new();
                    next
                }
            };
            if ref_bases.contains(&next.hash) {
                hashes.insert(next.hash, index);
            }
            resolved[index] = Some(next);
            remaining -= 1;
        }
        ensure!(remaining < before, "pack contains unresolved delta bases");
    }
    Ok(entries
        .iter()
        .zip(resolved)
        .map(|(e, object)| (object.unwrap().hash, e.crc, e.start))
        .collect())
}

struct TreeNode {
    tree: usize,
    output_offset: Option<usize>,
    size: usize,
}

struct DeltaTree {
    root: usize,
    input_size: usize,
    output_size: usize,
    children: Vec<(usize, usize)>,
}

fn plan_offset_trees(entries: &[Entry]) -> Result<Option<(Vec<DeltaTree>, Vec<TreeNode>)>> {
    // Reference deltas can depend on a hash computed later in the file.
    if entries
        .iter()
        .any(|entry| matches!(entry.base, Base::Ref(_)))
    {
        return Ok(None);
    }
    let offsets: HashMap<_, _> = entries
        .iter()
        .enumerate()
        .map(|(i, e)| (e.start, i))
        .collect();
    let mut trees = Vec::<DeltaTree>::new();
    let mut nodes = Vec::<TreeNode>::with_capacity(entries.len());
    for (index, entry) in entries.iter().enumerate() {
        if let Base::Offset(offset) = entry.base {
            let &parent_index = offsets.get(&offset).context("missing base offset")?;
            let parent = nodes.get(parent_index).context("invalid base order")?;
            let (_, size) = delta_header(&entry.payload, parent.size)?;
            let tree = &mut trees[parent.tree];
            let input_size = tree.input_size + 12 + entry.payload.len();
            let output_size = tree.output_size + size;
            if input_size > MAX_TREE_PACKET || output_size > MAX_TREE_PACKET {
                return Ok(None);
            }
            nodes.push(TreeNode {
                tree: parent.tree,
                output_offset: Some(tree.output_size),
                size,
            });
            tree.input_size = input_size;
            tree.output_size = output_size;
            tree.children.push((index, parent_index));
        } else {
            nodes.push(TreeNode {
                tree: trees.len(),
                output_offset: None,
                size: entry.payload.len(),
            });
            trees.push(DeltaTree {
                root: index,
                input_size: 8 + entry.payload.len(),
                output_size: 0,
                children: Vec::new(),
            });
        }
    }
    Ok(Some((trees, nodes)))
}

fn fill_tree_packet(tree: &DeltaTree, entries: &[Entry], nodes: &[TreeNode], packet: &mut [u8]) {
    let root = &entries[tree.root].payload;
    let (header, bytes) = packet.split_at_mut(8);
    header[..4].copy_from_slice(&(tree.output_size as u32).to_le_bytes());
    header[4..].copy_from_slice(&(root.len() as u32).to_le_bytes());
    let (base, mut suffix) = bytes.split_at_mut(root.len());
    base.copy_from_slice(root);
    for &(node, parent) in &tree.children {
        let parent = &nodes[parent];
        let delta = &entries[node].payload;
        let (header, bytes) = suffix.split_at_mut(12);
        let token = parent.output_offset.map_or(0, |offset| offset as u32 + 1);
        header[..4].copy_from_slice(&token.to_le_bytes());
        header[4..8].copy_from_slice(&(parent.size as u32).to_le_bytes());
        header[8..].copy_from_slice(&(delta.len() as u32).to_le_bytes());
        let (dst, rest) = bytes.split_at_mut(delta.len());
        dst.copy_from_slice(delta);
        suffix = rest;
    }
}

fn rust_tree(tree: &DeltaTree, entries: &[Entry], nodes: &[TreeNode]) -> Result<Vec<u8>> {
    let mut output = vec![0; tree.output_size];
    for &(node, parent) in &tree.children {
        let start = nodes[node].output_offset.unwrap();
        let (decoded, target) = output.split_at_mut(start);
        let parent = &nodes[parent];
        let base = match parent.output_offset {
            Some(start) => &decoded[start..start + parent.size],
            None => entries[tree.root].payload.as_slice(),
        };
        let delta = &entries[node].payload;
        let (at, size) = delta_header(delta, base.len())?;
        let mut target = &mut target[..size];
        replay_delta(base, delta, at, size, |bytes| {
            let (dst, rest) = std::mem::take(&mut target).split_at_mut(bytes.len());
            dst.copy_from_slice(bytes);
            target = rest;
        })?;
    }
    Ok(output)
}

fn resolve_offset_trees(
    entries: &[Entry],
    mut guest: Option<&mut Guest>,
) -> Result<Option<Vec<IndexRow>>> {
    let Some((trees, nodes)) = plan_offset_trees(entries)? else {
        return Ok(None);
    };
    let mut hashes = vec![[0; 20]; entries.len()];
    for tree in trees {
        let entry = &entries[tree.root];
        hashes[tree.root] = object_hash(entry.kind, &entry.payload);
        if tree.children.is_empty() {
            continue;
        }
        let mut consume = |decoded: &[u8]| {
            ensure!(
                decoded.len() == tree.output_size,
                "invalid delta batch length"
            );
            for &(node, _) in &tree.children {
                let start = nodes[node].output_offset.unwrap();
                let end = start + nodes[node].size;
                hashes[node] = object_hash(entry.kind, &decoded[start..end]);
            }
            Ok(())
        };
        if let Some(guest) = guest.as_deref_mut() {
            guest.with_array_input(
                "delta_tree",
                1,
                tree.input_size,
                |packet| {
                    fill_tree_packet(&tree, entries, &nodes, packet);
                    Ok(())
                },
                consume,
            )?;
        } else {
            consume(&rust_tree(&tree, entries, &nodes)?)?;
        }
    }
    Ok(Some(
        entries
            .iter()
            .zip(hashes)
            .map(|(entry, hash)| (hash, entry.crc, entry.start))
            .collect(),
    ))
}

fn write_index(mut rows: Vec<IndexRow>, pack_hash: &[u8]) -> Vec<u8> {
    rows.sort_unstable_by_key(|row| (row.0, row.2));
    let mut index = Vec::new();
    index.extend_from_slice(b"\xfftOc\x00\x00\x00\x02");
    let mut offsets = [0_u32; 256];
    for (hash, _, _) in &rows {
        offsets[hash[0] as usize] += 1;
    }
    let mut total = 0_u32;
    for count in offsets {
        total += count;
        index.extend_from_slice(&total.to_be_bytes());
    }
    for (hash, _, _) in &rows {
        index.extend_from_slice(hash);
    }
    for (_, crc, _) in &rows {
        index.extend_from_slice(&crc.to_be_bytes());
    }
    let mut large = Vec::new();
    for (_, _, offset) in rows {
        let offset = if offset < 0x80000000 {
            offset
        } else {
            let slot = 0x80000000 | large.len() as u32;
            large.push(u64::from(offset));
            slot
        };
        index.extend_from_slice(&offset.to_be_bytes());
    }
    for offset in large {
        index.extend_from_slice(&offset.to_be_bytes());
    }
    index.extend_from_slice(pack_hash);
    let checksum = Sha1::digest(&index);
    index.extend_from_slice(&checksum);
    index
}

pub fn run(mut guest: Option<&mut Guest>, output: &Path, inputs: &[&Path]) -> Result<()> {
    let [input] = inputs else {
        bail!("pack study expects one pack file")
    };
    let pack = fs::read(input)?;
    let start = Instant::now();
    let (mut entries, pack_hash) = read_entries(&pack, guest.as_deref_mut())?;
    let read = start.elapsed();
    drop(pack);
    let start = Instant::now();
    let resolved = match resolve_offset_trees(&entries, guest.as_deref_mut())? {
        Some(rows) => rows,
        None => resolve(&mut entries, guest)?,
    };
    let resolve = start.elapsed();
    let index = write_index(resolved, &pack_hash);
    fs::write(output, index)?;
    eprintln!(
        "objects={} deltas={} read_ms={:.3} resolve_ms={:.3}",
        entries.len(),
        entries
            .iter()
            .filter(|e| !matches!(e.base, Base::Full))
            .count(),
        read.as_secs_f64() * 1000.0,
        resolve.as_secs_f64() * 1000.0
    );
    Ok(())
}
