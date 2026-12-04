mod reader;
#[cfg(target_arch = "x86_64")]
mod sha_pair;
mod stream;

use crate::aot::Guest;
use anyhow::{Context, Result, bail, ensure};
use sha1::{Digest, Sha1};
use std::borrow::Cow;
use std::cmp::Reverse;
use std::collections::{HashMap, HashSet, hash_map::Entry as MapEntry};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::Path;
use std::time::Instant;

type Oid = [u8; 20];
// Matching Object's alignment lets the forward resolver reuse its Vec
// allocation when it collects index rows.
#[repr(align(8))]
struct IndexRow(Oid, u32, u32);
const MAX_OBJECT: usize = 32 * 1024 * 1024;
const MAX_TREE_PACKET: usize = 2 * MAX_OBJECT;
const TARGET_BATCH_OUTPUT: usize = 2 * 1024 * 1024;
const EXTERNAL_BASE: u32 = 1 << 31;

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
    size: usize,
    payload: Vec<u8>,
    deferred: Option<DeferredRoot>,
}

struct DeferredRoot {
    start: u32,
    compressed_size: u32,
    hash: Oid,
}

struct Object {
    kind: u8,
    base_bytes: Option<Vec<u8>>,
    hash: Oid,
}

fn object_header(kind: u8, size: usize) -> ([u8; 32], usize) {
    let name = match kind {
        1 => "commit",
        2 => "tree",
        3 => "blob",
        4 => "tag",
        _ => unreachable!(),
    };
    let mut buffer = [0; 32];
    let mut into = buffer.as_mut_slice();
    write!(into, "{name} {size}\0").expect("object header fits");
    let remaining = into.len();
    (buffer, buffer.len() - remaining)
}

fn object_hasher(kind: u8, size: usize) -> Sha1 {
    let (header, length) = object_header(kind, size);
    let mut hash = Sha1::new();
    hash.update(&header[..length]);
    hash
}

fn supports_pair_hashing() -> bool {
    #[cfg(target_arch = "x86_64")]
    return sha_pair::available();
    #[cfg(not(target_arch = "x86_64"))]
    return false;
}

fn object_hash_pair(a_kind: u8, a: &[u8], b_kind: u8, b: &[u8]) -> (Oid, Oid) {
    #[cfg(target_arch = "x86_64")]
    {
        let (a_header, a_len) = object_header(a_kind, a.len());
        let (b_header, b_len) = object_header(b_kind, b.len());
        // The cache checks CPU support once and queues only bodies of 64 bytes or more.
        unsafe { sha_pair::digest_pair((&a_header[..a_len], a), (&b_header[..b_len], b)) }
    }
    #[cfg(not(target_arch = "x86_64"))]
    {
        (object_hash(a_kind, a), object_hash(b_kind, b))
    }
}

fn object_hash(kind: u8, bytes: &[u8]) -> Oid {
    let mut hash = object_hasher(kind, bytes.len());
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
        .map(|(e, object)| IndexRow(object.unwrap().hash, e.crc, e.start))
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
                size: entry.size,
            });
            trees.push(DeltaTree {
                root: index,
                input_size: 8 + entry.size,
                output_size: 0,
                children: Vec::new(),
            });
        }
    }
    Ok(Some((trees, nodes)))
}

fn fill_tree_packet(
    tree: &DeltaTree,
    root_size: usize,
    entries: &[Entry],
    nodes: &[TreeNode],
    packet: &mut [u8],
    fill_root: impl FnOnce(&mut [u8]) -> Result<()>,
) -> Result<()> {
    let (header, bytes) = packet.split_at_mut(8);
    header[..4].copy_from_slice(&(tree.output_size as u32).to_le_bytes());
    header[4..].copy_from_slice(&(root_size as u32).to_le_bytes());
    // The following delta header contributes a spare output byte for zlib.
    fill_root(&mut bytes[..root_size + 1])?;
    let mut suffix = &mut bytes[root_size..];
    for &(node, parent) in &tree.children {
        let parent = &nodes[parent];
        let delta = &entries[node].payload;
        let token = parent.output_offset.map_or(0, |offset| offset as u32 + 1);
        suffix = write_delta_record(suffix, token, parent.size, delta);
    }
    Ok(())
}

fn write_delta_record<'a>(
    packet: &'a mut [u8],
    token: u32,
    base_size: usize,
    delta: &[u8],
) -> &'a mut [u8] {
    let (header, bytes) = packet.split_at_mut(12);
    header[..4].copy_from_slice(&token.to_le_bytes());
    header[4..8].copy_from_slice(&(base_size as u32).to_le_bytes());
    header[8..].copy_from_slice(&(delta.len() as u32).to_le_bytes());
    let (target, next) = bytes.split_at_mut(delta.len());
    target.copy_from_slice(delta);
    next
}

fn rust_tree<'a>(
    batch: &[(usize, usize)],
    origin: usize,
    output_bytes: usize,
    entries: &[Entry],
    nodes: &[TreeNode],
    external: impl Fn(usize) -> Option<&'a [u8]>,
) -> Result<Vec<u8>> {
    let mut output = vec![0; output_bytes];
    for &(node, parent) in batch {
        let start = nodes[node].output_offset.unwrap() - origin;
        let (decoded, target) = output.split_at_mut(start);
        let base = match external(parent) {
            Some(bytes) => bytes,
            None => {
                let start = nodes[parent].output_offset.unwrap() - origin;
                &decoded[start..start + nodes[parent].size]
            }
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

// Keep only cross-batch parents between calls. The original host plan
// supplies the dependency order and identifies a prior batch by entry index.
fn resolve_batched_tree(
    tree: &DeltaTree,
    root: &[u8],
    entries: &[Entry],
    nodes: &[TreeNode],
    hashes: &mut [Oid],
    mut guest: Option<&mut Guest>,
) -> Result<()> {
    let last_uses: HashMap<_, _> = tree
        .children
        .iter()
        .map(|&(child, parent)| (parent, child))
        .collect();
    let mut retained = HashMap::<usize, Vec<u8>>::new();
    let mut remaining = tree.children.as_slice();
    let kind = entries[tree.root].kind;
    while let Some(&(first, _)) = remaining.first() {
        let origin = nodes[first].output_offset.unwrap();
        let mut count = 0;
        let mut output_bytes = 0;
        let mut command_bytes = 0;
        let mut external_bytes = 0;
        let mut offsets = HashMap::new();
        let mut bases = Vec::<&[u8]>::new();
        for &(child, parent) in remaining {
            let size = nodes[child].size;
            if count > 0 && output_bytes + size > TARGET_BATCH_OUTPUT {
                break;
            }
            count += 1;
            output_bytes += size;
            command_bytes += 12 + entries[child].payload.len();
            if parent < first
                && let MapEntry::Vacant(slot) = offsets.entry(parent)
            {
                let bytes = if parent == tree.root {
                    root
                } else {
                    retained
                        .get(&parent)
                        .context("missing retained delta base")?
                };
                slot.insert(external_bytes);
                bases.push(bytes);
                external_bytes += bytes.len();
            }
        }
        let (batch, suffix) = remaining.split_at(count);
        let last = batch[count - 1].0;
        let mut keep = Vec::new();
        let mut consume = |decoded: &[u8]| {
            ensure!(decoded.len() == output_bytes, "invalid delta batch length");
            for &(child, _) in batch {
                let start = nodes[child].output_offset.unwrap() - origin;
                let data = &decoded[start..start + nodes[child].size];
                hashes[child] = object_hash(kind, data);
                if last_uses.get(&child).is_some_and(|&use_at| use_at > last) {
                    keep.push((child, data.to_vec()));
                }
            }
            Ok(())
        };
        if let Some(guest) = guest.as_deref_mut() {
            guest.with_array_input(
                "delta_tree",
                1,
                8 + external_bytes + command_bytes,
                |packet| {
                    let (header, bytes) = packet.split_at_mut(8);
                    header[..4].copy_from_slice(&u32::try_from(output_bytes)?.to_le_bytes());
                    header[4..].copy_from_slice(&u32::try_from(external_bytes)?.to_le_bytes());
                    let mut tail = bytes;
                    for base in bases {
                        let (target, next) = tail.split_at_mut(base.len());
                        target.copy_from_slice(base);
                        tail = next;
                    }
                    for &(child, parent) in batch {
                        let token = if parent < first {
                            EXTERNAL_BASE | offsets[&parent] as u32
                        } else {
                            (nodes[parent].output_offset.unwrap() - origin) as u32 + 1
                        };
                        tail = write_delta_record(
                            tail,
                            token,
                            nodes[parent].size,
                            &entries[child].payload,
                        );
                    }
                    Ok(())
                },
                consume,
            )?;
        } else {
            let output = rust_tree(batch, origin, output_bytes, entries, nodes, |parent| {
                if parent == tree.root {
                    Some(root)
                } else {
                    retained.get(&parent).map(Vec::as_slice)
                }
            })?;
            consume(&output)?;
        }
        retained.retain(|node, _| last_uses[node] > last);
        retained.extend(keep);
        remaining = suffix;
    }
    Ok(())
}

fn should_split_tree(tree: &DeltaTree) -> bool {
    // External bases can make a split input larger than the original. This
    // bound keeps every packet within the same limits as the whole-tree path.
    tree.children.len() > 1
        && tree.output_size > TARGET_BATCH_OUTPUT
        && tree.input_size + tree.output_size <= MAX_TREE_PACKET
}

fn resolve_offset_trees(
    entries: &mut [Entry],
    (mut trees, nodes): (Vec<DeltaTree>, Vec<TreeNode>),
    file: &mut File,
    mut guest: Option<&mut Guest>,
) -> Result<Vec<IndexRow>> {
    let mut hashes = vec![[0; 20]; entries.len()];
    let mut packed = Vec::new();
    let mut root_scratch = Vec::new();
    let mut decoder = reader::Decoder::new();
    if trees.iter().any(should_split_tree) {
        // Reuse the largest packet storage on subsequent batches.
        trees.sort_by_key(|tree| {
            Reverse(if should_split_tree(tree) {
                tree.output_size
            } else {
                0
            })
        });
    }
    for tree in trees {
        let entry = &entries[tree.root];
        let kind = entry.kind;
        let size = entry.size;
        hashes[tree.root] = entry
            .deferred
            .as_ref()
            .map_or_else(|| object_hash(kind, &entry.payload), |root| root.hash);
        if tree.children.is_empty() {
            entries[tree.root].payload = Vec::new();
            continue;
        }
        if let Some(root) = &entry.deferred {
            let length = root.compressed_size as usize;
            if packed.len() < length {
                packed.resize(length, 0);
            }
            file.seek(SeekFrom::Start(u64::from(root.start)))?;
            file.read_exact(&mut packed[..length])?;
        }
        let mut fill_root = |target: &mut [u8]| {
            if let Some(root) = &entry.deferred {
                let compressed = &packed[..root.compressed_size as usize];
                decoder.base(compressed, target, size)?;
                ensure!(
                    object_hash(kind, &target[..size]) == root.hash,
                    "base hash changed during indexing"
                );
            } else {
                target[..size].copy_from_slice(&entry.payload);
            }
            Ok(())
        };
        let mut consume = |decoded: &[u8]| {
            ensure!(
                decoded.len() == tree.output_size,
                "invalid delta batch length"
            );
            for &(node, _) in &tree.children {
                let start = nodes[node].output_offset.unwrap();
                let end = start + nodes[node].size;
                hashes[node] = object_hash(kind, &decoded[start..end]);
            }
            Ok(())
        };
        let split = should_split_tree(&tree);
        if !split && let Some(guest) = guest.as_deref_mut() {
            guest.with_array_input(
                "delta_tree",
                1,
                tree.input_size,
                |packet| fill_tree_packet(&tree, size, entries, &nodes, packet, fill_root),
                consume,
            )?;
        } else {
            let root = if entry.deferred.is_some() {
                if root_scratch.len() <= size {
                    root_scratch.resize(size + 1, 0);
                }
                fill_root(&mut root_scratch[..size + 1])?;
                &root_scratch[..size]
            } else {
                &entry.payload
            };
            if split {
                resolve_batched_tree(
                    &tree,
                    root,
                    entries,
                    &nodes,
                    &mut hashes,
                    guest.as_deref_mut(),
                )?;
            } else {
                consume(&rust_tree(
                    &tree.children,
                    0,
                    tree.output_size,
                    entries,
                    &nodes,
                    |parent| (parent == tree.root).then_some(root),
                )?)?;
            }
        }
        entries[tree.root].payload = Vec::new();
        for (index, _) in tree.children {
            entries[index].payload = Vec::new();
        }
    }
    Ok(entries
        .iter()
        .zip(hashes)
        .map(|(entry, hash)| IndexRow(hash, entry.crc, entry.start))
        .collect())
}

fn index_fanout(rows: &[IndexRow]) -> [u32; 256] {
    let mut offsets = [0; 256];
    for row in rows {
        offsets[row.0[0] as usize] += 1;
    }
    let mut total = 0;
    for count in &mut offsets {
        total += *count;
        *count = total;
    }
    offsets
}

fn index_order(rows: &mut [IndexRow]) {
    rows.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| a.2.cmp(&b.2)));
}

fn bucket_index(rows: &mut [IndexRow], ends: &[u32; 256]) {
    // Git's fanout table gives each first byte a disjoint destination range.
    // Partition in place, then compare full IDs and offsets within each range.
    let mut next = [0; 256];
    next[1..].copy_from_slice(&ends[..255]);
    let mut start = 0;
    for (bucket, &end) in ends.iter().enumerate() {
        while next[bucket] < end {
            let current = next[bucket] as usize;
            let target = rows[current].0[0] as usize;
            if target == bucket {
                next[bucket] += 1;
            } else {
                rows.swap(current, next[target] as usize);
                next[target] += 1;
            }
        }
        index_order(&mut rows[start..end as usize]);
        start = end as usize;
    }
}

fn write_index(mut rows: Vec<IndexRow>, pack_hash: &[u8]) -> Vec<u8> {
    let ends = index_fanout(&rows);
    bucket_index(&mut rows, &ends);
    let mut index = Vec::with_capacity(8 + 4 * ends.len() + rows.len() * 28 + 40);
    index.extend_from_slice(b"\xfftOc\x00\x00\x00\x02");
    for count in ends {
        index.extend_from_slice(&count.to_be_bytes());
    }
    for IndexRow(hash, _, _) in &rows {
        index.extend_from_slice(hash);
    }
    for IndexRow(_, crc, _) in &rows {
        index.extend_from_slice(&crc.to_be_bytes());
    }
    let mut large = Vec::new();
    for IndexRow(_, _, offset) in rows {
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
    let mut file = File::open(input)?;
    let metadata = file.metadata()?;
    let mut deferred = metadata.is_file();
    let start = Instant::now();
    if deferred {
        match stream::read(&file, metadata.len(), guest.as_deref_mut())? {
            stream::Scan::Complete(rows, checksum, stats) => {
                let objects = rows.len();
                fs::write(output, write_index(rows, &checksum))?;
                eprintln!(
                    "objects={objects} deltas={} scan_ms={:.3} cache_hits={} reread_objects={} reread_bytes={}",
                    stats.deltas,
                    start.elapsed().as_secs_f64() * 1000.0,
                    stats.hits,
                    stats.reread,
                    stats.reread_bytes,
                );
                return Ok(());
            }
            // REF_DELTA may refer forward by object ID. Resolve it from a full catalog.
            stream::Scan::RefDelta => deferred = false,
            stream::Scan::RereadBudget => (),
        }
        file.rewind()?;
    }
    let mut catalog = reader::read_catalog(&mut file, guest.as_deref_mut(), deferred)?;
    let trees = match &catalog {
        Some((entries, _)) => plan_offset_trees(entries)?,
        None => None,
    };
    if deferred && trees.is_none() {
        // Forward references and oversize batches use the serial resolver.
        drop(catalog.take());
        file.rewind()?;
        catalog = reader::read_catalog(&mut file, guest.as_deref_mut(), false)?;
    }
    let (mut entries, pack_hash) = catalog.context("missing pack catalog")?;
    let read = start.elapsed();
    let start = Instant::now();
    let resolved = match trees {
        Some(trees) => resolve_offset_trees(&mut entries, trees, &mut file, guest)?,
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

#[cfg(all(test, target_arch = "x86_64"))]
#[test]
fn paired_object_hash_matches_independent_sha1() {
    if !supports_pair_hashing() {
        return;
    }
    for a_len in 64..=190 {
        let a = (0..a_len)
            .map(|i| (i * 13 + a_len) as u8)
            .collect::<Vec<_>>();
        for b_len in [64, 65, 110, 111, 112, 113, 127, 128, 4097] {
            let b = (0..b_len)
                .map(|i| (i * 17 + b_len) as u8)
                .collect::<Vec<_>>();
            assert_eq!(
                object_hash_pair(1, &a, 3, &b),
                (object_hash(1, &a), object_hash(3, &b))
            );
        }
    }
}
