// A fork parses against the prelude's symbol prefix. Replay its new spellings
// in parser order, then relocate only symbol fields in the packed syntax.
namespace squid_reuse_parse_packet;
namespace ast = squid_parse_ast;
namespace token = squid_parse_token;
import std;
import parse.ast;
import parse.lexer;
import parse.parser;
import parse.symbols;
import parse.token;
import support.bytes;
import support.error;
import support.native;

type Tree = ast::Tree;
type Pool = squid_parse_symbols::Pool;
type Writer = squid_bytes::Writer;
let ok = squid_error::Error.none;

// Compact fixed header: prefix (4) + count (4) + flags (1) + 12 table byte lengths (48) = 57 bytes.
let header_bytes: i64 = 57;

// Per-AST-tag relocation kind for tags 0..=114 (tag_rebind_let):
// 0 = none, 1 = node.a, 2 = node.b, 3 = node.c, 4 = node.a + node.b,
// 5 = node.a + extra[node.c + 1], 6 = extra[node.c + 4] if in bounds,
// 7 = extra[node.c + 1].
let reloc_kind: u8[115] = [
    0, 5, 5, 5, 4, 1, 1, 1, 1, 1,
    1, 1, 1, 0, 0, 4, 0, 0, 0, 1,
    1, 1, 0, 0, 1, 0, 0, 0, 1, 0,
    0, 1, 1, 0, 1, 0, 0, 0, 1, 1,
    1, 1, 0, 2, 0, 0, 0, 0, 1, 1,
    2, 0, 0, 1, 1, 0, 0, 0, 6, 0,
    2, 0, 0, 0, 0, 0, 1, 0, 0, 0,
    1, 0, 1, 1, 1, 0, 0, 0, 0, 0,
    0, 1, 0, 0, 1, 3, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 1, 0, 1, 0, 2,
    0, 1, 1, 0, 0, 0, 1, 0, 1, 0,
    0, 3, 1, 7, 0,
];

fn append_raw<T>(items: const T[:], packet: u8[>..<]&) {
    if items.len == 0 { return; }
    packet.append(bytes_of(items));
}

fn collect_relocs(tree: const Tree&, prefix: u32, relocs: u32[>..<]&) -> bool {
    relocs.clear();
    let nodes = tree.nodes.items;
    let extra = tree.extra.items;
    let elen = extra.len;
    if nodes.len >= 0x40000000 || elen >= 0x40000000 { return false; }
    for node, ni in nodes {
        let tag = node.tag;
        if tag > ast::tag_rebind_let { return false; }
        let kind = reloc_kind[tag];
        if kind == 0 { continue; }
        if kind == 1 {
            if node.a > prefix { relocs.push(((ni as u32) << 2) | 0); }
        } else if kind == 2 {
            if node.b > prefix { relocs.push(((ni as u32) << 2) | 1); }
        } else if kind == 5 {
            let slot = node.c as i64 + 1;
            if slot < elen && extra[slot] > prefix { relocs.push(((slot as u32) << 2) | 3); }
            if node.a > prefix { relocs.push(((ni as u32) << 2) | 0); }
        } else if kind == 4 {
            if node.a > prefix { relocs.push(((ni as u32) << 2) | 0); }
            if node.b > prefix { relocs.push(((ni as u32) << 2) | 1); }
        } else if kind == 6 {
            let slot = node.c as i64 + 4;
            if slot < elen && extra[slot] > prefix { relocs.push(((slot as u32) << 2) | 3); }
        } else if kind == 7 {
            let slot = node.c as i64 + 1;
            if slot < elen && extra[slot] > prefix { relocs.push(((slot as u32) << 2) | 3); }
        } else {
            if node.c > prefix { relocs.push(((ni as u32) << 2) | 2); }
        }
    }
    return true;
}

fn write_tree(tree: const Tree&, relocs: const u32[:], writer: Writer, packet: u8[>..<]&) -> bool {
    let b0 = bytes_of(tree.nodes.items).len;
    let b1 = bytes_of(tree.spans.items).len;
    let b2 = bytes_of(tree.extra.items).len;
    let b3 = bytes_of(tree.roots.items).len;
    let b4 = bytes_of(tree.runtime_names.items).len;
    let b5 = bytes_of(tree.constant_names.items).len;
    let b6 = bytes_of(tree.test_meta.items).len;
    let b7 = bytes_of(tree.declaration_traits.items).len;
    let b8 = bytes_of(tree.declaration_nodes.items).len;
    let b9 = bytes_of(tree.operator_origins.items).len;
    let b10 = bytes_of(tree.type_conversion_origins.items).len;
    let b11 = bytes_of(relocs).len;
    if b0 > 0xffffffff || b1 > 0xffffffff || b2 > 0xffffffff || b3 > 0xffffffff ||
       b4 > 0xffffffff || b5 > 0xffffffff || b6 > 0xffffffff || b7 > 0xffffffff ||
       b8 > 0xffffffff || b9 > 0xffffffff || b10 > 0xffffffff || b11 > 0xffffffff { return false; }
    writer.write_u32(b0 as u32);
    writer.write_u32(b1 as u32);
    writer.write_u32(b2 as u32);
    writer.write_u32(b3 as u32);
    writer.write_u32(b4 as u32);
    writer.write_u32(b5 as u32);
    writer.write_u32(b6 as u32);
    writer.write_u32(b7 as u32);
    writer.write_u32(b8 as u32);
    writer.write_u32(b9 as u32);
    writer.write_u32(b10 as u32);
    writer.write_u32(b11 as u32);
    append_raw(tree.nodes.items, packet);
    append_raw(tree.spans.items, packet);
    append_raw(tree.extra.items, packet);
    append_raw(tree.roots.items, packet);
    append_raw(tree.runtime_names.items, packet);
    append_raw(tree.constant_names.items, packet);
    append_raw(tree.test_meta.items, packet);
    append_raw(tree.declaration_traits.items, packet);
    append_raw(tree.declaration_nodes.items, packet);
    append_raw(tree.operator_origins.items, packet);
    append_raw(tree.type_conversion_origins.items, packet);
    append_raw(relocs, packet);
    return true;
}

fn seedLocalPool(local: Pool&, seed: const Pool&) -> bool {
    local.bytes.resize(0);
    local.entries.resize(0);
    if seed.entries.len != 0 {
        local.bytes.append(seed.bytes.items);
        local.entries.append(seed.entries.items);
    }
    if seed.buckets.len == 0 {
        if local.buckets.len != 0 { squid_parse_symbols::zeroBuckets(local.buckets.items); }
    } else if local.buckets.len == seed.buckets.len {
        local.buckets.items.move_from(seed.buckets.items);
    } else {
        local.buckets.resize(0);
        local.buckets.append(seed.buckets.items);
    }
    return local.bytes.failure == ok && local.entries.failure == ok && local.buckets.failure == ok;
}

fn encodeWithSeededScratch(source: const u8[:], seed: const Pool&, tokens: token::Token[>..<]&, comments: token::Token[>..<]&, diagnostics: squid_parse_lexer::Diagnostic[>..<]&, local: Pool&, tree: Tree&, packet: u8[>..<]&) -> bool {
    packet.clear();
    tokens.clear();
    comments.clear();
    diagnostics.clear();
    var lexed=squid_parse_lexer::init(tokens,comments,diagnostics);
    if squid_parse_lexer::lex(source,lexed)!=ok || diagnostics.len!=0 {return false;}

    // Reset only the suffix added past the seed prefix without re-copying seed bytes/entries.
    if local.entries.len != seed.entries.len || local.bytes.len != seed.bytes.len {
        local.bytes.resize(seed.bytes.len);
        local.entries.resize(seed.entries.len);
        if seed.buckets.len == 0 {
            if local.buckets.len != 0 { squid_parse_symbols::zeroBuckets(local.buckets.items); }
        } else if local.buckets.len == seed.buckets.len {
            local.buckets.items.move_from(seed.buckets.items);
        } else {
            local.buckets.resize(0);
            local.buckets.append(seed.buckets.items);
        }
        if local.bytes.failure!=ok || local.entries.failure!=ok || local.buckets.failure!=ok {return false;}
    }
    if ast::resetPooled(tree)!=ok {return false;}
    let parsed=squid_parse_parser::parse(source,tokens,local,tree);
    if parsed!=ok || tree.diagnostics.len!=0 {return false;}

    let prefix_u32 = seed.entries.len as u32;
    let new_count = (local.entries.len - seed.entries.len) as u32;
    var relocs: u32[>..<] = [];
    if new_count != 0 && !collect_relocs(tree, prefix_u32, relocs) { return false; }
    let writer=Writer{packet};
    writer.write_u32(prefix_u32);
    writer.write_u32(new_count);
    var flags:u8=0;
    if tree.has_typed_staging {flags|=1;}
    writer.write_u8(flags);
    if !write_tree(tree,relocs[..],writer,packet) {return false;}
    for entry in local.entries.items[seed.entries.len..] {
        writer.write_u32(entry.len);
        writer.write_u64(entry.hash);
        writer.write(local.bytes.items[entry.offset..entry.offset+entry.len]);
    }
    return true;
}

fn encodeWithScratch(source: const u8[:], seed: const Pool&, tokens: token::Token[>..<]&, comments: token::Token[>..<]&, diagnostics: squid_parse_lexer::Diagnostic[>..<]&, local: Pool&, tree: Tree&, packet: u8[>..<]&) -> bool {
    if !seedLocalPool(local, seed) { return false; }
    return encodeWithSeededScratch(source, seed, tokens, comments, diagnostics, local, tree, packet);
}

fn encode(source: const u8[:], seed: const Pool&, packet: u8[>..<]&) -> bool {
    var tokens: token::Token[>..<]=[];
    var comments: token::Token[>..<]=[];
    var diagnostics: squid_parse_lexer::Diagnostic[>..<]=[];
    var local,error=squid_parse_symbols::initPooled();
    if error!=ok {return false;}
    var tree,tree_error=ast::initPooled();
    if tree_error!=ok {local.deinit();return false;}
    let result=encodeWithScratch(source,seed,tokens,comments,diagnostics,local,tree,packet);
    tree.deinit();
    local.deinit();
    return result;
}

fn read_table_mem<T,B>(packet: const u8[:], at:i64&, length:i64, table: B&, witness: T) -> bool {
    if length < 0 || length > packet.len - at { return false; }
    if length == 0 { table.items = default<T[:]>(); table.len = 0; return true; }
    var sample: T[1] = [witness];
    let elem_size = bytes_of(sample[..]).len;
    if elem_size <= 0 || length % elem_size != 0 { return false; }
    let count = length / elem_size;
    if table.ensureExact(count) != ok { return false; }
    let target = table.storage[..count];
    let dst = bytes_of(target);
    assert(dst.len == length);
    squid_native::copy_flat(dst[0], packet[at], length as u64);
    at += length;
    table.items = target;
    table.len = count;
    return true;
}

fn read_table_persist<T,B>(shared: u64, id: u32, kind: u32, at: i64&, total: i64, length: i64, table: B&, witness: T) -> bool {
    if length < 0 || length > total - at { return false; }
    if length == 0 { table.items = default<T[:]>(); table.len = 0; return true; }
    var sample: T[1] = [witness];
    let elem_size = bytes_of(sample[..]).len;
    if elem_size <= 0 || length % elem_size != 0 { return false; }
    let count = length / elem_size;
    if table.ensureExact(count) != ok { return false; }
    let target = table.storage[..count];
    let dst = bytes_of(target);
    assert(dst.len == length);
    if !squid_native::persist_read_at(shared, id, kind, at as u64, dst[0], length as u64) { return false; }
    at += length;
    table.items = target;
    table.len = count;
    return true;
}

inline fn relocate(prefix:u32, names:const u32[:], symbol: u32&) -> bool {
    let sym = symbol;
    if sym <= prefix { return true; }
    let index = (sym - prefix - 1) as i64;
    if index >= names.len { return false; }
    let mapped = names[index];
    if mapped == 0 { return false; }
    symbol = mapped;
    return true;
}

fn relocate_tree(tree: Tree&, prefix:u32, names:const u32[:]) -> bool {
    let nodes = tree.nodes.items;
    let extra = tree.extra.items;
    let elen = extra.len;
    let nlen = names.len;
    for &node in nodes {
        let tag = node.tag;
        if tag > ast::tag_rebind_let { return false; }
        let kind = reloc_kind[tag];
        if kind == 0 { continue; }
        if kind == 1 {
            let sym = node.a;
            if sym > prefix {
                let index = (sym - prefix - 1) as i64;
                if index >= nlen { return false; }
                let mapped = names[index];
                if mapped == 0 { return false; }
                node.a = mapped;
            }
            continue;
        }
        if kind == 2 {
            if !relocate(prefix, names, node.b) { return false; }
            continue;
        }
        if kind == 5 {
            let slot = node.c as i64 + 1;
            if slot >= elen || !relocate(prefix, names, extra[slot]) { return false; }
            if !relocate(prefix, names, node.a) { return false; }
            continue;
        }
        if kind == 4 {
            if !relocate(prefix, names, node.a) || !relocate(prefix, names, node.b) { return false; }
            continue;
        }
        if kind == 6 {
            let slot = node.c as i64 + 4;
            if slot < elen && !relocate(prefix, names, extra[slot]) { return false; }
            continue;
        }
        if kind == 7 {
            let slot = node.c as i64 + 1;
            if slot >= elen || !relocate(prefix, names, extra[slot]) { return false; }
            continue;
        }
        if !relocate(prefix, names, node.c) { return false; }
    }
    let metas = tree.test_meta.items;
    for &meta in metas { if !relocate(prefix, names, meta.display_name) { return false; } }
    let origins = tree.operator_origins.items;
    for &origin in origins { if !relocate(prefix, names, origin.member) { return false; } }
    return true;
}

fn relocate_tree_indexed(tree: Tree&, prefix: u32, names: const u32[:], relocs: const u32[:]) -> bool {
    let nodes = tree.nodes.items;
    let extra = tree.extra.items;
    let nlen = names.len;
    let nodes_len = nodes.len;
    let extra_len = extra.len;
    for entry in relocs {
        let kind = entry & 3;
        let idx = (entry >> 2) as i64;
        if kind == 0 {
            if idx >= nodes_len { return false; }
            let sym = nodes[idx].a;
            if sym > prefix {
                let ni = (sym - prefix - 1) as i64;
                if ni >= nlen || names[ni] == 0 { return false; }
                nodes[idx].a = names[ni];
            }
        } else if kind == 1 {
            if idx >= nodes_len { return false; }
            let sym = nodes[idx].b;
            if sym > prefix {
                let ni = (sym - prefix - 1) as i64;
                if ni >= nlen || names[ni] == 0 { return false; }
                nodes[idx].b = names[ni];
            }
        } else if kind == 2 {
            if idx >= nodes_len { return false; }
            let sym = nodes[idx].c;
            if sym > prefix {
                let ni = (sym - prefix - 1) as i64;
                if ni >= nlen || names[ni] == 0 { return false; }
                nodes[idx].c = names[ni];
            }
        } else {
            if idx >= extra_len { return false; }
            let sym = extra[idx];
            if sym > prefix {
                let ni = (sym - prefix - 1) as i64;
                if ni >= nlen || names[ni] == 0 { return false; }
                extra[idx] = names[ni];
            }
        }
    }
    let metas = tree.test_meta.items;
    for &meta in metas { if !relocate(prefix, names, meta.display_name) { return false; } }
    let origins = tree.operator_origins.items;
    for &origin in origins { if !relocate(prefix, names, origin.member) { return false; } }
    return true;
}

fn read_names_into(tail: const u8[:], count: u32, symbols: Pool&, out: u32[:]) -> bool {
    if (count as i64) * 12 > tail.len { return false; }
    var check: i64 = 0;
    for index in 0..count {
        if tail.len - check < 12 { return false; }
        let length = squid_bytes::get_u32(tail, check) as i64;
        check += 12;
        if length > tail.len - check { return false; }
        check += length;
    }
    if check != tail.len { return false; }
    var pos: i64 = 0;
    for index in 0..count {
        let length = squid_bytes::get_u32(tail, pos) as i64;
        let hash = squid_bytes::get_u64(tail, pos + 4);
        pos += 12;
        let symbol, error = symbols.intern_hashed(tail[pos..pos + length], hash);
        if error != ok { return false; }
        out[index] = symbol;
        pos += length;
    }
    return true;
}

fn decode(packet: const u8[:], symbols: Pool&, tree: Tree&, recorded: squid_parse_parser::ScratchIdBuffer?=null) -> bool {
    if packet.len < header_bytes { return false; }
    let prefix = squid_bytes::get_u32(packet, 0);
    let count = squid_bytes::get_u32(packet, 4);
    let flags = packet[8];
    if flags > 3 || prefix > symbols.entries.len { return false; }
    var lens: i64[12] = [0; 12];
    for i in 0..12 { lens[i] = squid_bytes::get_u32(packet, 9 + i * 4) as i64; }
    var parsed, error = ast::initPooledEmpty();
    if error != ok { return false; }
    var at: i64 = header_bytes;
    let tables_ok =
        read_table_mem(packet, at, lens[0], parsed.nodes, default<ast::Node>()) &&
        read_table_mem(packet, at, lens[1], parsed.spans, default<ast::Span>()) &&
        read_table_mem(packet, at, lens[2], parsed.extra, 0 as u32) &&
        read_table_mem(packet, at, lens[3], parsed.roots, 0 as u32) &&
        read_table_mem(packet, at, lens[4], parsed.runtime_names, default<ast::RuntimeName>()) &&
        read_table_mem(packet, at, lens[5], parsed.constant_names, default<ast::RuntimeName>()) &&
        read_table_mem(packet, at, lens[6], parsed.test_meta, default<ast::TestMeta>()) &&
        read_table_mem(packet, at, lens[7], parsed.declaration_traits, default<ast::DeclarationTraits>()) &&
        read_table_mem(packet, at, lens[8], parsed.declaration_nodes, default<ast::DeclarationNodes>()) &&
        read_table_mem(packet, at, lens[9], parsed.operator_origins, default<ast::OperatorOrigin>()) &&
        read_table_mem(packet, at, lens[10], parsed.type_conversion_origins, default<ast::TypeConversionOrigin>()) &&
        parsed.nodes.len != 0 && parsed.nodes.len == parsed.spans.len;
    if !tables_ok || lens[11] < 0 || (lens[11] % 4) != 0 || lens[11] > packet.len - at { parsed.deinit(); return false; }
    var relocs: u32[>..<] = [];
    if lens[11] != 0 {
        relocs.resize(lens[11] / 4, 0);
        let dst = bytes_of(relocs[..]);
        squid_native::copy_flat(dst[0], packet[at], lens[11] as u64);
        at += lens[11];
    }
    let tail = packet[at..];
    var small_names: u32[256] = [0; 256];
    var heap_names: u32[>..<] = [];
    var names_ok = false;
    var reloc_ok = false;
    if count <= 256 {
        let slice = small_names[..count];
        names_ok = read_names_into(tail, count, symbols, slice);
        if names_ok {
            reloc_ok = relocate_tree_indexed(parsed, prefix, slice, relocs[..]);
            if reloc_ok && recorded { recorded.append(slice); }
        }
    } else {
        heap_names.resize(count as i64, 0);
        names_ok = read_names_into(tail, count, symbols, heap_names[..]);
        if names_ok {
            reloc_ok = relocate_tree_indexed(parsed, prefix, heap_names[..], relocs[..]);
            if reloc_ok && recorded { recorded.append(heap_names[..]); }
        }
    }
    if !names_ok || !reloc_ok { parsed.deinit(); return false; }
    parsed.has_typed_staging = (flags & 1) != 0;
    tree.deinit();
    tree = ast::canonical(parsed);
    return true;
}

// Decode directly from the shared persist_queue arena into the tree's pooled
// tables, copying only the 57-byte header, compact reloc list, and small symbol tail.
fn decodeFromPersist(shared: u64, id: u32, kind: u32, total_size: i64, symbols: Pool&, tree: Tree&, recorded: squid_parse_parser::ScratchIdBuffer?=null) -> bool {
    if total_size < header_bytes { return false; }
    var hdr: u8[57] = [0; 57];
    if !squid_native::persist_read_at(shared, id, kind, 0, hdr[0], header_bytes as u64) { return false; }
    let prefix = squid_bytes::get_u32(hdr[..], 0);
    let count = squid_bytes::get_u32(hdr[..], 4);
    let flags = hdr[8];
    if flags > 3 || prefix > symbols.entries.len { return false; }
    var lens: i64[12] = [0; 12];
    var table_total: i64 = 0;
    for i in 0..12 {
        let l = squid_bytes::get_u32(hdr[..], 9 + i * 4) as i64;
        lens[i] = l;
        table_total += l;
    }
    if header_bytes + table_total > total_size || (lens[11] % 4) != 0 { return false; }
    var parsed, error = ast::initPooledEmpty();
    if error != ok { return false; }
    var at: i64 = header_bytes;
    let tables_ok =
        read_table_persist(shared, id, kind, at, total_size, lens[0], parsed.nodes, default<ast::Node>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[1], parsed.spans, default<ast::Span>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[2], parsed.extra, 0 as u32) &&
        read_table_persist(shared, id, kind, at, total_size, lens[3], parsed.roots, 0 as u32) &&
        read_table_persist(shared, id, kind, at, total_size, lens[4], parsed.runtime_names, default<ast::RuntimeName>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[5], parsed.constant_names, default<ast::RuntimeName>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[6], parsed.test_meta, default<ast::TestMeta>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[7], parsed.declaration_traits, default<ast::DeclarationTraits>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[8], parsed.declaration_nodes, default<ast::DeclarationNodes>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[9], parsed.operator_origins, default<ast::OperatorOrigin>()) &&
        read_table_persist(shared, id, kind, at, total_size, lens[10], parsed.type_conversion_origins, default<ast::TypeConversionOrigin>()) &&
        parsed.nodes.len != 0 && parsed.nodes.len == parsed.spans.len;
    if !tables_ok { parsed.deinit(); return false; }
    var relocs: u32[>..<] = [];
    if lens[11] != 0 {
        relocs.resize(lens[11] / 4, 0);
        let dst = bytes_of(relocs[..]);
        if !squid_native::persist_read_at(shared, id, kind, at as u64, dst[0], lens[11] as u64) { parsed.deinit(); return false; }
        at += lens[11];
    }
    let tail_len = total_size - at;
    if count == 0 {
        if tail_len != 0 { parsed.deinit(); return false; }
        parsed.has_typed_staging = (flags & 1) != 0;
        tree.deinit();
        tree = ast::canonical(parsed);
        return true;
    }
    var stack_tail: u8[4096] = [0; 4096];
    var heap_tail: u8[>..<] = [];
    var small_names: u32[256] = [0; 256];
    var heap_names: u32[>..<] = [];
    var names_ok = false;
    var reloc_ok = false;
    if tail_len <= 4096 {
        if tail_len != 0 && !squid_native::persist_read_at(shared, id, kind, at as u64, stack_tail[0], tail_len as u64) {
            parsed.deinit();
            return false;
        }
        let tail = stack_tail[..tail_len];
        if count <= 256 {
            let slice = small_names[..count];
            names_ok = read_names_into(tail, count, symbols, slice);
            if names_ok {
                reloc_ok = relocate_tree_indexed(parsed, prefix, slice, relocs[..]);
                if reloc_ok && recorded { recorded.append(slice); }
            }
        } else {
            heap_names.resize(count as i64, 0);
            names_ok = read_names_into(tail, count, symbols, heap_names[..]);
            if names_ok {
                reloc_ok = relocate_tree_indexed(parsed, prefix, heap_names[..], relocs[..]);
                if reloc_ok && recorded { recorded.append(heap_names[..]); }
            }
        }
    } else {
        heap_tail.resize(tail_len, 0);
        if !squid_native::persist_read_at(shared, id, kind, at as u64, heap_tail[0], tail_len as u64) {
            parsed.deinit();
            return false;
        }
        let tail = heap_tail[..tail_len];
        if count <= 256 {
            let slice = small_names[..count];
            names_ok = read_names_into(tail, count, symbols, slice);
            if names_ok {
                reloc_ok = relocate_tree_indexed(parsed, prefix, slice, relocs[..]);
                if reloc_ok && recorded { recorded.append(slice); }
            }
        } else {
            heap_names.resize(count as i64, 0);
            names_ok = read_names_into(tail, count, symbols, heap_names[..]);
            if names_ok {
                reloc_ok = relocate_tree_indexed(parsed, prefix, heap_names[..], relocs[..]);
                if reloc_ok && recorded { recorded.append(heap_names[..]); }
            }
        }
    }
    if !names_ok || !reloc_ok { parsed.deinit(); return false; }
    parsed.has_typed_staging = (flags & 1) != 0;
    tree.deinit();
    tree = ast::canonical(parsed);
    return true;
}
