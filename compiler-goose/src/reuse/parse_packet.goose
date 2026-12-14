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
import check.typed_staging;
import support.bytes;
import support.error;
import support.native;

type Tree = ast::Tree;
type Pool = squid_parse_symbols::Pool;
type Writer = squid_bytes::Writer;
let ok = squid_error::Error.none;

// Compact fixed header: prefix (4) + count (4) + flags (1) + 12 table byte lengths (48) = 57 bytes.
let header_bytes: i64 = 57;

// Compact unit summary metadata published as kind=1 alongside the full AST
// packet (kind=2), letting MAIN build the import graph and generated symbol
// tables without decoding full ASTs before check workers fork.
struct DeferredPair { a: u32 = 0, b: u32 = 0 }
struct DeferredImport {
    root: u32 = 0,
    is_export: bool = false,
    path: u32 = 0,
    namespace_: u32 = 0,
    bindings: ast::List = ast::List{..},
    span: ast::Span = ast::Span{..},
    pair_start: u32 = 0,
    pair_len: u32 = 0,
}
struct DeferredContract {
    root: u32 = 0,
    name: u32 = 0,
    is_private: bool = false,
    member_start: u32 = 0,
    member_len: u32 = 0,
}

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

fn hasDotByte(text: const u8[:]) -> bool {
    for ch in text { if ch == '.' as u8 { return true; } }
    return false;
}

fn treeNeedsLiveValues(tree: const Tree&, pool: const Pool&) -> bool {
    if !tree.has_typed_staging { return false; }
    for node in tree.nodes.items {
        if node.tag != ast::tag_intrinsic { continue; }
        let operation, staged = squid_check_typed_staging::lookup(pool.get(node.a));
        if staged && operation != squid_check_typed_staging::Op.evaluate { return true; }
    }
    return false;
}

fn encodeSummaryHeader(tree: const Tree&, local: const Pool&, prefix: u32, new_count: u32, sym_tail: const u8[:], out: u8[>..<]&) -> bool {
    out.clear();
    if tree.nodes.len > 0xffffffff { return false; }
    var imports_roots: u32[>..<] = [];
    var contracts_roots: u32[>..<] = [];
    var gen_pairs: DeferredPair[>..<] = [];
    for root in tree.roots.items {
        let node = tree.node(root);
        let tag = node.tag;
        if tag == ast::tag_import_decl || tag == ast::tag_export_decl {
            imports_roots.push(root);
        } else if tag == ast::tag_contract_decl {
            contracts_roots.push(root);
            for member in tree.children(node.b) {
                gen_pairs.push(DeferredPair { a: node.a, b: tree.node(member).a });
            }
        } else if tag == ast::tag_value_decl {
            let decl = tree.value_decl(root);
            if !decl.runtime && decl.annotation != 0 && hasDotByte(local.get(decl.name)) {
                var body = decl.body;
                while body != 0 && tree.node(body).tag == ast::tag_group { body = tree.node(body).a; }
                if body != 0 && tree.node(body).tag == ast::tag_record && tree.node(body).a == 0 {
                    for field in tree.children(body) {
                        gen_pairs.push(DeferredPair { a: decl.name, b: tree.node(field).a });
                    }
                }
            }
        }
    }
    let writer = Writer { out };
    writer.write_u32(prefix);
    writer.write_u32(new_count);
    writer.write_u32(tree.nodes.len as u32);
    var flags: u8 = 0;
    if tree.has_typed_staging { flags |= 1; }
    if treeNeedsLiveValues(tree, local) { flags |= 2; }
    writer.write_u8(flags);
    writer.write_u32(imports_roots.len as u32);
    writer.write_u32(contracts_roots.len as u32);
    writer.write_u32(gen_pairs.len as u32);
    writer.write_u32(sym_tail.len as u32);
    for root in imports_roots {
        let info = tree.import_decl(root);
        let is_exp: u8 = if tree.node(root).tag == ast::tag_export_decl { 1 } else { 0 };
        writer.write_u32(root);
        writer.write_u8(is_exp);
        writer.write_u32(info.path);
        writer.write_u32(info.namespace_);
        writer.write_u32(info.bindings.start);
        writer.write_u32(info.bindings.len);
        writer.write_u32(info.path_span.start);
        writer.write_u32(info.path_span.end);
        let blist = tree.list(info.bindings);
        writer.write_u32(blist.len as u32);
        for binding in blist {
            let names = tree.import_binding(binding);
            writer.write_u32(names.name);
            writer.write_u32(names.alias);
        }
    }
    for root in contracts_roots {
        let node = tree.node(root);
        let is_priv: u8 = if ast::declaration_traits(tree, root).private { 1 } else { 0 };
        writer.write_u32(root);
        writer.write_u32(node.a);
        writer.write_u8(is_priv);
        let body = tree.node(node.b);
        var val_members: u32[>..<] = [];
        for member in tree.list(ast::List { start: body.a, len: body.b, .. }) {
            let mn = tree.node(member);
            if mn.tag == ast::tag_contract_value_member { val_members.push(mn.a); }
        }
        writer.write_u32(val_members.len as u32);
        for m in val_members { writer.write_u32(m); }
    }
    for pair in gen_pairs {
        writer.write_u32(pair.a);
        writer.write_u32(pair.b);
    }
    if sym_tail.len != 0 { writer.write(sym_tail); }
    return true;
}

fn encodeWithSeededScratchAndHeader(source: const u8[:], seed: const Pool&, tokens: token::Token[>..<]&, comments: token::Token[>..<]&, diagnostics: squid_parse_lexer::Diagnostic[>..<]&, local: Pool&, tree: Tree&, packet: u8[>..<]&, header: u8[>..<]&) -> bool {
    header.clear();
    if !encodeWithSeededScratch(source, seed, tokens, comments, diagnostics, local, tree, packet) { return false; }
    let prefix_u32 = seed.entries.len as u32;
    let new_count = (local.entries.len - seed.entries.len) as u32;
    var table_total: i64 = 0;
    for i in 0..12 { table_total += squid_bytes::get_u32(packet[..], 9 + i * 4) as i64; }
    let tail_off = header_bytes + table_total;
    if tail_off > packet.len { return false; }
    return encodeSummaryHeader(tree, local, prefix_u32, new_count, packet[tail_off..], header);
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

inline fn mapLocalSym(prefix: u32, names: const u32[:], sym: u32) -> u32, bool {
    if sym <= prefix { return sym, true; }
    let idx = (sym - prefix - 1) as i64;
    if idx >= names.len || names[idx] == 0 { return 0, false; }
    return names[idx], true;
}

fn decodeSummaryBody(
    bytes: const u8[:],
    body_end: i64,
    prefix: u32,
    imp_count: i64,
    con_count: i64,
    gen_count: i64,
    names_slice: const u32[:],
    recorded: squid_parse_parser::ScratchIdBuffer&,
    out_gen_start: u32&,
    out_gen_len: u32&,
    out_imports: DeferredImport[>..<]&,
    out_contracts: DeferredContract[>..<]&,
    out_pairs: DeferredPair[>..<]&,
    out_contract_members: u32[>..<]&,
) -> bool {
    var at: i64 = 29;
    out_imports.clear();
    out_contracts.clear();
    out_pairs.clear();
    out_contract_members.clear();
    for _ in 0..imp_count {
        if body_end - at < 33 { return false; }
        let root = squid_bytes::get_u32(bytes, at); at += 4;
        let is_exp = bytes[at] != 0; at += 1;
        let raw_path = squid_bytes::get_u32(bytes, at); at += 4;
        let raw_ns = squid_bytes::get_u32(bytes, at); at += 4;
        let bstart = squid_bytes::get_u32(bytes, at); at += 4;
        let blen = squid_bytes::get_u32(bytes, at); at += 4;
        let sstart = squid_bytes::get_u32(bytes, at); at += 4;
        let send = squid_bytes::get_u32(bytes, at); at += 4;
        let pcount = squid_bytes::get_u32(bytes, at) as i64; at += 4;
        if pcount * 8 > body_end - at { return false; }
        let path, ok_p = mapLocalSym(prefix, names_slice, raw_path);
        let ns, ok_n = mapLocalSym(prefix, names_slice, raw_ns);
        if !ok_p || !ok_n { return false; }
        let pstart = out_pairs.len as u32;
        for _ in 0..pcount {
            let raw_bn = squid_bytes::get_u32(bytes, at); at += 4;
            let raw_ba = squid_bytes::get_u32(bytes, at); at += 4;
            let bn, ok1 = mapLocalSym(prefix, names_slice, raw_bn);
            let ba, ok2 = mapLocalSym(prefix, names_slice, raw_ba);
            if !ok1 || !ok2 { return false; }
            out_pairs.push(DeferredPair { a: bn, b: ba });
        }
        out_imports.push(DeferredImport {
            root: root, is_export: is_exp, path: path, namespace_: ns,
            bindings: ast::List { start: bstart, len: blen, .. },
            span: ast::Span { start: sstart, end: send, .. },
            pair_start: pstart, pair_len: pcount as u32,
        });
    }
    for _ in 0..con_count {
        if body_end - at < 13 { return false; }
        let root = squid_bytes::get_u32(bytes, at); at += 4;
        let raw_name = squid_bytes::get_u32(bytes, at); at += 4;
        let is_priv = bytes[at] != 0; at += 1;
        let mcount = squid_bytes::get_u32(bytes, at) as i64; at += 4;
        if mcount * 4 > body_end - at { return false; }
        let cname, ok_c = mapLocalSym(prefix, names_slice, raw_name);
        if !ok_c { return false; }
        let mstart = out_contract_members.len as u32;
        for _ in 0..mcount {
            let raw_m = squid_bytes::get_u32(bytes, at); at += 4;
            let ms, ok_m = mapLocalSym(prefix, names_slice, raw_m);
            if !ok_m { return false; }
            out_contract_members.push(ms);
        }
        out_contracts.push(DeferredContract {
            root: root, name: cname, is_private: is_priv,
            member_start: mstart, member_len: mcount as u32,
        });
    }
    if gen_count * 8 != body_end - at { return false; }
    let gstart = out_pairs.len as u32;
    for _ in 0..gen_count {
        let raw_a = squid_bytes::get_u32(bytes, at); at += 4;
        let raw_b = squid_bytes::get_u32(bytes, at); at += 4;
        let ma, ok1 = mapLocalSym(prefix, names_slice, raw_a);
        let mb, ok2 = mapLocalSym(prefix, names_slice, raw_b);
        if !ok1 || !ok2 { return false; }
        out_pairs.push(DeferredPair { a: ma, b: mb });
    }
    if names_slice.len != 0 { recorded.append(names_slice); }
    out_gen_start = gstart;
    out_gen_len = gen_count as u32;
    return true;
}

fn decodeSummaryBytes(
    bytes: const u8[:],
    symbols: Pool&,
    recorded: squid_parse_parser::ScratchIdBuffer&,
    out_node_count: i64&,
    out_live_values: bool&,
    out_gen_start: u32&,
    out_gen_len: u32&,
    out_imports: DeferredImport[>..<]&,
    out_contracts: DeferredContract[>..<]&,
    out_pairs: DeferredPair[>..<]&,
    out_contract_members: u32[>..<]&,
) -> bool {
    if bytes.len < 29 { return false; }
    let prefix = squid_bytes::get_u32(bytes, 0);
    let count = squid_bytes::get_u32(bytes, 4);
    let node_count = squid_bytes::get_u32(bytes, 8) as i64;
    let flags = bytes[12];
    let imp_count = squid_bytes::get_u32(bytes, 13) as i64;
    let con_count = squid_bytes::get_u32(bytes, 17) as i64;
    let gen_count = squid_bytes::get_u32(bytes, 21) as i64;
    let tail_len = squid_bytes::get_u32(bytes, 25) as i64;
    if flags > 3 || prefix > symbols.entries.len || node_count <= 0 || tail_len > bytes.len - 29 { return false; }
    let body_end = bytes.len - tail_len;
    let tail = bytes[body_end..];
    var ok = false;
    if count == 0 {
        if tail_len != 0 { return false; }
        var empty: u32[1] = [0; 1];
        ok = decodeSummaryBody(bytes, body_end, prefix, imp_count, con_count, gen_count, empty[..0], recorded, out_gen_start, out_gen_len, out_imports, out_contracts, out_pairs, out_contract_members);
    } else if count <= 256 {
        var small_names: u32[256] = [0; 256];
        let slice = small_names[..count];
        if !read_names_into(tail, count, symbols, slice) { return false; }
        ok = decodeSummaryBody(bytes, body_end, prefix, imp_count, con_count, gen_count, slice, recorded, out_gen_start, out_gen_len, out_imports, out_contracts, out_pairs, out_contract_members);
    } else {
        var heap_names: u32[>..<] = [];
        heap_names.resize(count as i64, 0);
        if !read_names_into(tail, count, symbols, heap_names[..]) { return false; }
        ok = decodeSummaryBody(bytes, body_end, prefix, imp_count, con_count, gen_count, heap_names[..], recorded, out_gen_start, out_gen_len, out_imports, out_contracts, out_pairs, out_contract_members);
    }
    if !ok { return false; }
    out_node_count = node_count;
    out_live_values = (flags & 2) != 0;
    return true;
}

// Decode a deferred AST directly from persist_queue kind=2 using already-interned
// symbol mappings (zero symbol-tail reading or re-interning, single indexed reloc pass).
fn decodeTreeFromPersistMapped(shared: u64, id: u32, kind: u32, total_size: i64, parse_names: const u32[:], checking_ids: const u32[:], tree: Tree&, expected_prefix: i64 = -1) -> bool {
    if total_size < header_bytes { return false; }
    var hdr: u8[57] = [0; 57];
    if !squid_native::persist_read_at(shared, id, kind, 0, hdr[0], header_bytes as u64) { return false; }
    let prefix = squid_bytes::get_u32(hdr[..], 0);
    let count = squid_bytes::get_u32(hdr[..], 4);
    let flags = hdr[8];
    if flags > 3 || (count as i64) != parse_names.len { return false; }
    if expected_prefix >= 0 && (prefix as i64) != expected_prefix { return false; }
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
    }
    var reloc_ok = true;
    if checking_ids.len == 0 {
        if count != 0 { reloc_ok = relocate_tree_indexed(parsed, prefix, parse_names, relocs[..]); }
    } else {
        var prefix_identity = (prefix as i64) < checking_ids.len;
        if prefix_identity {
            for s in 1..((prefix as i64) + 1) {
                if checking_ids[s] != (s as u32) { prefix_identity = false; break; }
            }
        }
        if prefix_identity {
            if count != 0 {
                var small_map: u32[256] = [0; 256];
                var heap_map: u32[>..<] = [];
                if count <= 256 {
                    let slice = small_map[..count];
                    for old_id, i in parse_names {
                        if (old_id as i64) >= checking_ids.len || checking_ids[old_id] == 0 { reloc_ok = false; break; }
                        slice[i] = checking_ids[old_id];
                    }
                    if reloc_ok { reloc_ok = relocate_tree_indexed(parsed, prefix, slice, relocs[..]); }
                } else {
                    heap_map.resize(count as i64, 0);
                    for old_id, i in parse_names {
                        if (old_id as i64) >= checking_ids.len || checking_ids[old_id] == 0 { reloc_ok = false; break; }
                        heap_map[i] = checking_ids[old_id];
                    }
                    if reloc_ok { reloc_ok = relocate_tree_indexed(parsed, prefix, heap_map[..], relocs[..]); }
                }
            }
        } else {
            if count != 0 { reloc_ok = relocate_tree_indexed(parsed, prefix, parse_names, relocs[..]); }
            if reloc_ok { reloc_ok = relocate_tree(parsed, 0, checking_ids[1..]); }
        }
    }
    if !reloc_ok { parsed.deinit(); return false; }
    parsed.has_typed_staging = (flags & 1) != 0;
    tree.deinit();
    tree = ast::canonical(parsed);
    return true;
}
