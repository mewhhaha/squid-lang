// An image and its scalar relocations belong to the same committed Core revision.
// Fixed-width constant edits patch bytes in place; single-unit body edits replay
// only the changed bodies against the retained direct-backend state when sound.
namespace squid_reuse_body_image;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
namespace iface = squid_reuse_principal_interface;
namespace types = squid_check_types;
import check.core;
import check.types;
import check.wire_schema;
import reuse.body_shape;
import reuse.dependency_consumer;
import reuse.partial_dependency;
import reuse.principal_interface;
import reuse.project;
import direct.direct;
import direct.proven;
import driver.index_proofs;
import direct.emit;
import direct.fork_reach;
import direct.leaving_closures;
import direct.lambda_sets;
import direct.function;
import direct.types;
import direct.relocations;
import direct.writer;
import direct.map;
import support.error;
import support.option;
import compile;

type Core=core::Module;
type Prepared=squid_reuse_partial_dependency::Prepared;
type Emission=squid_reuse_partial_dependency::Result;

struct LayoutReceipt {
    analysis_version:u32=0,
    proof_sites:u32[:]=default<u32[:]>(),
    // Options are immutable for this session. Runtime checks store local
    // proof kinds, strict checks store the skip and F32 read flags per unit.
    proof_kinds:u32[:]=default<u32[:]>(),
    valid:bool=false,
    non_staged:squid_check_wire_schema::NonStagedReceipt=squid_check_wire_schema::NonStagedReceipt{},
    staged_dep_units_valid:bool=false,
    staged_dep_units:u32[:]=default<u32[:]>(),
    staged_value_digest:u64=0,
    kernel_dep_units:u32[:]=default<u32[:]>(),
}
fn deinitLayoutReceipt(receipt:LayoutReceipt&) {
    squid_reuse_dependency_consumer::freeU32s(receipt.proof_sites);
    squid_reuse_dependency_consumer::freeU32s(receipt.proof_kinds);
    squid_reuse_dependency_consumer::freeU32s(receipt.staged_dep_units);
    squid_reuse_dependency_consumer::freeU32s(receipt.kernel_dep_units);
    receipt=LayoutReceipt{};
}
// Receipts live in one open session with immutable compiler options. Node
// coordinates are valid only after comparing every non-borrowed Core module,
// including types, call edges, captures, handler evidence and layouts. LSS
// and finite storage walks ignore scalar payloads. Bounds proofs do not.
let analysis_version:u32=3;
enum Match { incompatible, identical, literals, operators }

// The flow visitor sees the same two children and result type for these
// scalar operations. Arithmetic can change traps and bounds, so this weaker
// match only licenses callback sets, never byte relocation or proof reuse.
fn binaryArithmetic(op:core::Op)->bool {
    match op {
        add,sub,mul,div,rem,bit_and,bit_or,bit_xor=>{return true;},
        _=>{return false;},
    }
}

fn matchInputs(previous:const Prepared&,next:const Prepared&)->Match {
    if previous.entry!=next.entry || previous.units.len!=next.units.len {return Match.incompatible;}
    var result=Match.identical;
    for unit,i in next.units {
        if next.borrowed[i] {continue;}
        let old .= previous.units[i];
        if previous.paths[i]!=next.paths[i] || old.nodes.len!=unit.nodes.len {return Match.incompatible;}
        // Compare all non-node tables using the generated schema. Check the
        // nodes separately so an opcode change cannot take the literal path.
        if !squid_reuse_body_shape::same_check_core_Module_header(old,unit) {return Match.incompatible;}
        for node,j in unit.nodes {
            var prior=old.nodes[j];
            if prior.op!=node.op {
                if node.tag!=core::Tag.scalar || !binaryArithmetic(prior.op) || !binaryArithmetic(node.op) {return Match.incompatible;}
                prior.op=node.op;
                result=Match.operators;
            }
            if !squid_reuse_body_shape::same_check_core_Node(prior,node) {return Match.incompatible;}
            if prior.a!=node.a && result==Match.identical {result=Match.literals;}
        }
    }
    return result;
}

// Called only after matchInputs found a literal-only change. The proof
// pass would take the same branches up to the first changed word it read.
// Reject the entire unit if it read any F32 word, including through imports.
fn canRestoreStrict(flags:const u32[:],previous:const Prepared&,next:const Prepared&,skip:const bool[:])->bool {
    if flags.len!=next.units.len || skip.len!=flags.len {return false;}
    for unit,i in next.units {
        if ((flags[i] & squid_index_proofs::skipped_unit)!=0)!=skip[i] {return false;}
        if next.borrowed[i] {continue;}
        for node,j in unit.nodes {
            if node.a==previous.units[i].nodes[j].a {continue;}
            if node.tag!=core::Tag.constant || node.ty!=types::f32_type || (flags[i] & squid_index_proofs::reads_f32)!=0 {return false;}
        }
    }
    return true;
}

fn sameCore(old:const Core&,next:const Core&)->bool {
    if old.nodes.len!=next.nodes.len || !squid_reuse_body_shape::same_check_core_Module_header(old,next) {return false;}
    for node,i in next.nodes {
        if !squid_reuse_body_shape::same_check_core_Node(old.nodes[i],node) || old.nodes[i].op!=node.op || old.nodes[i].a!=node.a {return false;}
    }
    return true;
}

// Find the units whose bounds proofs read the same Core as in the previous
// revision. A proof follows calls, types and invariants into other modules,
// so a unit counts only when everything it imports or names counts too.
fn unchangedUnits(source:const squid_reuse_project::Project&,previous:const Prepared&,next:const Prepared&,same:bool[>..]&) {
    let count=next.units.len;
    if source.lease==0 || source.units.len!=count || source.order.len!=count || previous.units.len!=count {return;}
    for unit,i in next.units {
        same.push(previous.paths[i]==next.paths[i] && (next.borrowed[i] || sameCore(previous.units[i],unit)));
    }
    var start:i64[>..<]=[];
    var named:u32[>..<]=[];
    var seen:u32[>..<]=[];
    seen.resize(count,0);
    for m,i in next.units {
        start.push(named.len);
        if !same[i] {continue;}
        let id=(i+1) as u32;
        seen[i]=id;
        if source.unit(id).implicit_prelude {nameUnit(source.prelude_unit,id,seen,named);}
        for edge in source.unitImports(id) {nameUnit(edge.target,id,seen,named);}
        for reference in m.references {nameUnit(reference.unit,id,seen,named);}
        for nominal in m.nominals {nameUnit(nominal.identity.unit,id,seen,named);}
        for node in m.types.nodes {if node.tag==types::Tag.nominal || node.tag==types::Tag.instance_selection {nameUnit(node.a,id,seen,named);}}
    }
    start.push(named.len);
    // Modules come after their imports in this order, so one pass usually settles it.
    loop {
        var settled=true;
        for id in source.order.items {
            let i=id-1;
            if !same[i] {continue;}
            for unit in named[start[i]..start[i+1]] {
                if !same[unit] {same[i]=false;settled=false;break;}
            }
        }
        if settled {return;}
    }
}

fn nameUnit(unit:u32,by:u32,seen:u32[>..<]&,named:u32[>..<]&) {
    // Built-in identities belong to no module.
    if unit==0 || unit>seen.len || seen[unit-1]==by {return;}
    seen[unit-1]=by;
    named.push(unit-1);
}

fn restoreProofSites(units:const Core[:],sites:const u32[:]) {
    squid_direct_proven::reset();
    var last:u32=0;
    for i in 0..sites.len/2 {
        let unit=sites[i*2];
        if last!=unit {
            squid_direct_proven::beginUnit(unit,units[unit-1].nodes.len as u32);
            last=unit;
        }
        let node,bits=squid_direct_proven::unpackSite(sites[i*2+1]);
        squid_direct_proven::bits[squid_direct_proven::unit_offsets[unit-1]+node]=bits;
    }
}

// Count live table payload and allocated hash slots, excluding arena
// slack, emitted bytecode, the checked project and unrelated codegen data.
fn summaryBytes(s:const emit::State&,proof_words:i64)->i64 {
    return proof_words*4+bytes_of(s.storage_summaries[..]).len+
        bytes_of(s.ls_lambdas[..]).len+bytes_of(s.ls_sets[..]).len+bytes_of(s.ls_field_entries[..]).len+
        bytes_of(s.ls_nodes.slots[..]).len+bytes_of(s.ls_globals.slots[..]).len+
        bytes_of(s.ls_global_results.slots[..]).len+bytes_of(s.ls_node_fields.slots[..]).len+
        bytes_of(s.ls_canonical_closures.slots[..]).len+bytes_of(s.recursive_globals.slots[..]).len;
}

fn collectProofSites(sites:u32[>..<]&) {
    for offset,i in squid_direct_proven::unit_offsets {
        if offset<0 {continue;}
        for node in 0..squid_direct_proven::unit_lengths[i] {
            let bits=squid_direct_proven::bits[offset+node];
            if bits!=0 {
                sites.push((i+1) as u32);
                sites.push(squid_direct_proven::packSite(node,bits));
            }
        }
    }
}

fn canSkipWireSchema(prev_receipt:const LayoutReceipt&,prev_core:const Prepared&,next:const Prepared&)->bool {
    if !prev_receipt.valid || prev_core.entry!=next.entry || prev_core.units.len!=next.units.len { return false; }
    if !next.borrowed[next.entry-1] { return false; }
    for u in prev_receipt.kernel_dep_units {
        if u==0 || (u as i64)>next.borrowed.len || !next.borrowed[u-1] { return false; }
    }
    for i in 0..next.units.len {
        if next.borrowed[i] { continue; }
        let nu .= next.units[i];
        let ou .= prev_core.units[i];
        if nu.kernels.len!=0 || nu.processes.len!=0 { return false; }
        if i>=next.unit_has_fork.len || i>=prev_core.unit_has_fork.len { return false; }
        if next.unit_has_fork[i]==0 || prev_core.unit_has_fork[i]==0 { return false; }
        if next.unit_has_fork[i]!=prev_core.unit_has_fork[i] { return false; }
        if prev_receipt.non_staged.kernel_count!=0 || prev_receipt.non_staged.process_count!=0 {
            if nu.associated.len!=ou.associated.len { return false; }
            for ai in 0..nu.associated.len {
                if nu.associated[ai].target!=ou.associated[ai].target { return false; }
                let nsp=nu.fieldSpelling(nu.associated[ai].member);
                let osp=ou.fieldSpelling(ou.associated[ai].member);
                if nsp.present!=osp.present { return false; }
                if nsp.present && nsp.value!=osp.value { return false; }
            }
        }
    }
    return true;
}
fn canReuseReceipt(prev:const LayoutReceipt&,cur:squid_check_wire_schema::NonStagedReceipt,next:const Prepared&)->bool {
    if !prev.valid { return false; }
    if !squid_check_wire_schema::sameNonStagedReceipt(prev.non_staged,cur) { return false; }
    if cur.kernel_staging_sites_count!=0 {
        if !prev.staged_dep_units_valid { return false; }
        for u in prev.staged_dep_units {
            if u==0 || (u as i64)>next.borrowed.len || !next.borrowed[u-1] { return false; }
        }
    }
    return true;
}

// Process handles bind only the config, command and reply schemas. The
// process implementation digest is a reuse guard, never a Wasm operand.
// A literal-only match fixes all Core coordinates and edges. Require the
// same dependency list too, and never apply this exception to body replay.
fn canRelocateProcess(prev:const LayoutReceipt&,cur:squid_check_wire_schema::NonStagedReceipt,deps:const u32[:])->bool {
    return prev.valid && cur.process_count!=0 && cur.kernel_count==0 && cur.kernel_staging_sites_count==0 &&
        squid_check_wire_schema::sameNonStagedLayout(prev.non_staged,cur) && prev.kernel_dep_units==deps;
}

struct Image {
    layout:reloc::Snapshot=reloc::Snapshot{},
    bytes:u8[:]=default<u8[:]>(),
    functions:i64=0,
    sparks_vectorized:i64=0,
    sparks_scalar_fallback:i64=0,
    receipt:LayoutReceipt=LayoutReceipt{}
}
fn deinit(image:Image&) {
    image.layout.deinit();
    squid_reuse_dependency_consumer::freeBytes(image.bytes);
    deinitLayoutReceipt(image.receipt);
    image=Image{};
}

struct Replay {
    valid:bool=false,
    used:bool=false,
    needs_reset:bool=false,
    types:wasmty::Types&,
    module:wasm::Module&,
    state:emit::State&
}

fn encode(out:u8[>..<]&,opcode:u8,value:u32)->bool {
    if opcode==wasm::OP_i32_const { wasm::sleb(out,value as! i32); return true; }
    if opcode==wasm::OP_f32_const { wasm::word(out,value); return true; }
    return false;
}

fn isSafeF32Relocation(old_bits:u32,new_bits:u32)->bool {
    if (old_bits & 0x7f800000)==0x7f800000 || (new_bits & 0x7f800000)==0x7f800000 { return false; }
    if old_bits==0 || old_bits==0x80000000 || old_bits==0x3f800000 || old_bits==0x40000000 || old_bits==0xc0000000 { return false; }
    if new_bits==0 || new_bits==0x80000000 || new_bits==0x3f800000 || new_bits==0x40000000 || new_bits==0xc0000000 { return false; }
    let old_le1=(old_bits & 0x7fffffff)<=0x3f800000;
    let new_le1=(new_bits & 0x7fffffff)<=0x3f800000;
    if old_le1!=new_le1 { return false; }
    let old_bf=(old_bits & 0x7f800000)<0x50000000;
    let new_bf=(new_bits & 0x7f800000)<0x50000000;
    return old_bf==new_bf;
}

fn relocate(image:Image&,previous:const Prepared&,next:const Prepared&,replay:Replay&,edits:u32[>..<]&,f32_only:bool)->i64 {
    if image.bytes.len==0 { return -1; }
    var changed=squid_direct_map::U64Map{};
    for unit,i in next.units {
        if next.borrowed[i] { continue; }
        let old .= previous.units[i];
        for node,id in unit.nodes {
            if node.tag==core::Tag.constant && node.a!=old.nodes[id].a {
                if f32_only && node.ty!=squid_check_types::f32_type { return -1; }
                if node.ty==squid_check_types::f32_type && !isSafeF32Relocation(old.nodes[id].a,node.a) { return -1; }
                changed.put(((unit.unit as u64)<<32) | id as u32,0);
            }
        }
    }
    if changed.count==0 { return 0; }
    var old_bytes:u8[>..<]=[];
    var new_bytes:u8[>..<]=[];
    var covered:u32=0;
    for site,i in image.layout.sites {
        let key=((site.unit as u64)<<32) | site.node;
        let count,found=changed.get(key);
        if !found { continue; }
        let old_val=previous.units[site.unit-1].nodes[site.node].a;
        let new_val=next.units[site.unit-1].nodes[site.node].a;
        if site.offset==reloc::f32_range_offset {
            // A range read has no bytes to patch. It neither covers this
            // literal nor excuses another use that requires re-emission.
            if squid_direct_function::bitsRangeF32(old_val)!=squid_direct_function::bitsRangeF32(new_val) { return -1; }
            continue;
        }
        if site.offset<0 || site.offset>=image.bytes.len { return -1; }
        let opcode=image.bytes[site.offset];
        if f32_only && opcode!=wasm::OP_f32_const { return -1; }
        if opcode==wasm::OP_f32_const && !isSafeF32Relocation(old_val,new_val) { return -1; }
        old_bytes.clear();new_bytes.clear();
        if !encode(old_bytes,opcode,old_val) { return -1; }
        let encoded=encode(new_bytes,opcode,new_val);
        let start=site.offset+1;
        if new_bytes.len!=old_bytes.len || start+old_bytes.len>image.bytes.len || image.bytes[start..start+old_bytes.len]!=old_bytes[..] { return -1; }
        edits.push(i as u32);
        if count==0 { covered++;changed.put(key,1); }
    }
    if covered!=changed.count { return -1; }
    applyOperands(image,next,replay,edits[..]);
    return edits.len;
}

// All widths, offsets and old encodings were validated before the first
// write. The session owns both buffers exclusively until sendBuild commits.
// Reapply the previous Core values if staging or reply validation declines.
fn applyOperands(image:Image&,next:const Prepared&,replay:Replay&,edits:const u32[:]) {
    let out=image.bytes;
    var new_bytes:u8[>..<]=[];
    for i in edits {
        let site=image.layout.sites[i];
        new_bytes.clear();
        let encoded=encode(new_bytes,out[site.offset],next.units[site.unit-1].nodes[site.node].a);
        for byte,j in new_bytes { out[site.offset+1+j]=byte; }
        // Keep the retained direct Module text in sync so a later structural replay sees patched constants.
        if replay.valid {
            if (i as i64)<image.layout.body_sites.len {
                let bs=image.layout.body_sites[i];
                let fn_body=replay.module.functions[bs.function].body;
                let text_at=fn_body.start+bs.site.offset+1;
                if text_at>=fn_body.start && text_at+new_bytes.len<=fn_body.start+fn_body.len {
                    for byte,j in new_bytes { replay.module.text[text_at+j]=byte; }
                } else {
                    replay.valid=false;
                }
            } else {
                replay.valid=false;
            }
        }
    }
}

// --- Structural per-body replay -----------------------------------------

fn sameUnit(a:const Core&,b:const Core&)->bool {
    if !squid_reuse_body_shape::same_check_core_Module(a,b) { return false; }
    for n,i in a.nodes {
        if n.tag==core::Tag.constant && n.a!=b.nodes[i].a { return false; }
    }
    return true;
}

fn resolveRef(units:const Core[:],m:const Core&,target:core::BindingRef)->core::BindingRef {
    var current=core::BindingRef{target.unit,target.binding};
    if current.unit==0 { current.unit=m.unit; }
    for step in 0..64 {
        if current.unit==0 || current.unit>units.len { return current; }
        let u .= units[current.unit-1];
        if current.binding>=u.bindings.len { return current; }
        let b=u.bindings[current.binding];
        if b.kind!=iface::Kind.external { return current; }
        var nu=b.target.unit;
        if nu==0 { nu=current.unit; }
        current=core::BindingRef{nu,b.target.binding};
    }
    return current;
}

fn sameImporter(old:const Core[:],updated:const Core[:],i:i64,edit:u32)->bool {
    var a=old[i];
    var b=updated[i];
    if a.bindings.len!=b.bindings.len { return false; }
    for x,at in a.bindings {
        var y=b.bindings[at];
        if x.target!=y.target {
            if x.kind!=iface::Kind.external || y.kind!=x.kind { return false; }
            let left=resolveRef(old,a,x.target);
            let right=resolveRef(updated,b,y.target);
            if left!=right || left.unit==edit || left.unit==a.unit || left.unit==0 { return false; }
            y.target=x.target;
        }
        if !squid_reuse_body_shape::same_check_core_Binding(x,y) { return false; }
    }
    b.bindings=a.bindings;
    return sameUnit(a,b);
}

struct LocalPair { old_id:u32, new_id:u32 }
struct LocalMap { items:LocalPair[>..<]=[] }
fn mapBind(m:LocalMap&,o:u32,n:u32) { m.items.push(LocalPair{o,n}); }
fn lookupLocal(m:const LocalMap&,o:u32)->u32,bool {
    var i=m.items.len;
    while i>0 {
        i-=1;
        if m.items[i].old_id==o { return m.items[i].new_id,true; }
    }
    return 0,false;
}

recursive fn samePattern(a:const Core&,pa:u32,b:const Core&,pb:u32,locals:LocalMap&,depth:i64)->bool {
    if depth>64 { return false; }
    let na=a.pattern(pa);
    let nb=b.pattern(pb);
    if na.tag!=nb.tag { return false; }
    match na.tag {
        wildcard=>{ return true; },
        bind=>{ mapBind(locals,na.a,nb.a); return true; },
        constant=>{
            if na.c!=nb.c { return false; }
            if na.c==2 {
                for i in 0..4 { if a.extra[na.a+i]!=b.extra[nb.a+i] { return false; } }
                return true;
            }
            return na.a==nb.a && na.b==nb.b;
        },
        constructor=>{
            if na.a!=nb.a || na.c!=nb.c || (na.b==0)!=(nb.b==0) { return false; }
            if na.b!=0 { return samePattern(a,na.b,b,nb.b,locals,depth+1); }
            return true;
        },
        product,collection=>{
            if na.tag==core::PatternTag.collection && na.c!=nb.c { return false; }
            let ca=a.patternChildren(pa);
            let cb=b.patternChildren(pb);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !samePattern(a,ca[i],b,cb[i],locals,depth+1) { return false; }
            }
            return true;
        },
        record_payload=>{
            if !core::sameCoreType(a,na.ty,b,nb.ty,0) { return false; }
            return samePattern(a,na.b,b,nb.b,locals,depth+1);
        },
        _=>{ return false; },
    }
}

fn sameProjection(a:const Core&,pa_id:u32,b:const Core&,pb_id:u32)->bool {
    let pa=a.projection(pa_id);
    let pb=b.projection(pb_id);
    if pa.nominal!=pb.nominal || pa.variants.len!=pb.variants.len { return false; }
    if !core::sameCoreType(a,pa.source_type,b,pb.source_type,0) || !core::sameCoreType(a,pa.result_type,b,pb.result_type,0) { return false; }
    if pa.field!=0 || pb.field!=0 {
        if !core::sameFieldSymbol(a,pa.field,b,pb.field) { return false; }
    }
    let va=a.projectionVariants(pa_id);
    let vb=b.projectionVariants(pb_id);
    if va.len!=vb.len { return false; }
    for i in 0..va.len {
        if va[i].tag!=vb[i].tag || !core::sameFieldSymbol(a,va[i].field,b,vb[i].field) { return false; }
    }
    return true;
}

recursive fn sameCoreExpr(old_units:const Core[:],a:const Core&,ia:u32,new_units:const Core[:],b:const Core&,ib:u32,locals:LocalMap&,blocks:LocalMap&,depth:i64)->bool {
    if depth>96 { return false; }
    if ia==0 || ib==0 { return ia==ib; }
    let na=a.node(ia);
    let nb=b.node(ib);
    if na.tag!=nb.tag || na.op!=nb.op { return false; }
    if na.borrow!=0 || nb.borrow!=0 {
        if (na.borrow<core::conditional_borrow || nb.borrow<core::conditional_borrow) && na.borrow!=nb.borrow { return false; }
        if a.borrowedIf(na.borrow)!=b.borrowedIf(nb.borrow) { return false; }
    }
    if !core::sameCoreType(a,na.ty,b,nb.ty,0) { return false; }
    match na.tag {
        constant=>{ return na.a==nb.a && na.b==nb.b && na.c==nb.c; },
        reference=>{
            let ra=a.references[na.a];
            let rb=b.references[nb.a];
            let local_a=(ra.unit==0 || ra.unit==a.unit) && a.bindings[ra.binding].kind!=iface::Kind.global && a.bindings[ra.binding].kind!=iface::Kind.external;
            let local_b=(rb.unit==0 || rb.unit==b.unit) && b.bindings[rb.binding].kind!=iface::Kind.global && b.bindings[rb.binding].kind!=iface::Kind.external;
            if local_a!=local_b { return false; }
            if local_a {
                let mapped,ok=lookupLocal(locals,ra.binding);
                return ok && mapped==rb.binding;
            }
            return resolveRef(old_units,a,ra)==resolveRef(new_units,b,rb);
        },
        scalar,logical,apply=>{
            if na.tag==core::Tag.scalar && na.c!=nb.c { return false; }
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
        },
        if_value=>{
            if !sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) { return false; }
            let lmark=locals.items.len;
            let ok1=sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
            locals.items.resize(lmark);
            if !ok1 { return false; }
            let ok2=sameCoreExpr(old_units,a,na.c,new_units,b,nb.c,locals,blocks,depth+1);
            locals.items.resize(lmark);
            return ok2;
        },
        if_stmt=>{
            if !sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) { return false; }
            let ma=a.branchMerges(ia);
            let mb=b.branchMerges(ib);
            if ma.len!=mb.len { return false; }
            let lmark=locals.items.len;
            var ok=sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
            if ok {
                for i in 0..ma.len {
                    let mapped,found=lookupLocal(locals,ma[i].then_binding);
                    if !found || mapped!=mb[i].then_binding { ok=false; break; }
                }
            }
            locals.items.resize(lmark);
            if !ok { return false; }
            ok=sameCoreExpr(old_units,a,na.c,new_units,b,nb.c,locals,blocks,depth+1);
            if ok {
                for i in 0..ma.len {
                    let mapped,found=lookupLocal(locals,ma[i].else_binding);
                    if !found || mapped!=mb[i].else_binding { ok=false; break; }
                }
            }
            locals.items.resize(lmark);
            if !ok { return false; }
            for i in 0..ma.len { mapBind(locals,ma[i].result,mb[i].result); }
            return true;
        },
        block_,suite=>{
            let bmark=blocks.items.len;
            if na.tag==core::Tag.block_ { mapBind(blocks,ia,ib); }
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { blocks.items.resize(bmark); return false; }
            let lmark=locals.items.len;
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) {
                    locals.items.resize(lmark);
                    blocks.items.resize(bmark);
                    return false;
                }
            }
            blocks.items.resize(bmark);
            return true;
        },
        bind=>{
            if na.c>=2 || nb.c>=2 {
                if na.c<2 || nb.c<2 { return false; }
                let mapped,ok=lookupLocal(locals,na.c-2);
                if !ok || mapped!=nb.c-2 { return false; }
            } else if na.c!=nb.c { return false; }
            if !sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1) { return false; }
            if !core::sameCoreType(a,a.binding(na.a).ty,b,b.binding(nb.a).ty,0) { return false; }
            mapBind(locals,na.a,nb.a);
            return true;
        },
        pattern_bind=>{
            if !sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1) { return false; }
            if (na.c==0)!=(nb.c==0) { return false; }
            if na.c!=0 {
                let fb_mark=locals.items.len;
                let ok_fb=sameCoreExpr(old_units,a,na.c,new_units,b,nb.c,locals,blocks,depth+1);
                locals.items.resize(fb_mark);
                if !ok_fb { return false; }
            }
            return samePattern(a,na.a,b,nb.a,locals,0);
        },
        return_=>{
            if !sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) { return false; }
            if na.b==0 || nb.b==0 { return na.b==nb.b; }
            let mapped,ok=lookupLocal(blocks,na.b);
            return ok && mapped==nb.b;
        },
        product,array,construct=>{
            if na.tag==core::Tag.construct {
                if na.a!=nb.a || na.c!=nb.c { return false; }
                return sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
            }
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        record=>{
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { return false; }
            let da=a.recordDestinations(ia);
            let db=b.recordDestinations(ib);
            if da.len!=db.len { return false; }
            for i in 0..ca.len {
                if da[i]!=db[i] { return false; }
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        project=>{
            if !sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) { return false; }
            return sameProjection(a,na.b,b,nb.b);
        },
        update=>{
            let ua=a.updateInfo(ia);
            let ub=b.updateInfo(ib);
            if (ua.self_binding==0)!=(ub.self_binding==0) { return false; }
            if !sameCoreExpr(old_units,a,ua.root,new_units,b,ub.root,locals,blocks,depth+1) { return false; }
            let pa=a.updatePath(ia);
            let pb=b.updatePath(ib);
            if pa.len!=pb.len { return false; }
            for i in 0..pa.len {
                if !sameProjection(a,pa[i],b,pb[i]) { return false; }
            }
            let sa=a.updateSelectors(ia);
            let sb=b.updateSelectors(ib);
            if sa.len!=sb.len { return false; }
            for i in 0..sa.len {
                if sa[i].kind!=sb[i].kind { return false; }
                if !core::sameCoreType(a,sa[i].source_type,b,sb[i].source_type,0) || !core::sameCoreType(a,sa[i].result_type,b,sb[i].result_type,0) { return false; }
                if sa[i].kind==core::UpdateKind.index {
                    if !sameCoreExpr(old_units,a,sa[i].index,new_units,b,sb[i].index,locals,blocks,depth+1) { return false; }
                } else if sa[i].kind==core::UpdateKind.comptime_field {
                    let binder,found=lookupLocal(locals,sa[i].projection);
                    if !found || binder!=sb[i].projection { return false; }
                } else {
                    if !sameProjection(a,sa[i].projection,b,sb[i].projection) { return false; }
                }
            }
            let lmark=locals.items.len;
            if ua.self_binding!=0 { mapBind(locals,ua.self_binding,ub.self_binding); }
            let ok=sameCoreExpr(old_units,a,ua.value,new_units,b,ub.value,locals,blocks,depth+1);
            locals.items.resize(lmark);
            return ok;
        },
        call=>{
            let ca=a.call(ia);
            let cb=b.call(ib);
            if resolveRef(old_units,a,ca.target)!=resolveRef(new_units,b,cb.target) { return false; }
            if ca.own!=cb.own || !core::sameCoreType(a,ca.callee_type,b,cb.callee_type,0) { return false; }
            if ca.arguments.len!=cb.arguments.len { return false; }
            for i in 0..ca.arguments.len {
                if !sameCoreExpr(old_units,a,ca.arguments[i],new_units,b,cb.arguments[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        array_op,storage=>{
            if na.c!=nb.c { return false; }
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        panic=>{ return a.panicMessage(ia)==b.panicMessage(ib); },
        spark=>{
            let sa=a.sparkInfo(ia);
            let sb=b.sparkInfo(ib);
            if sa.is_range!=sb.is_range { return false; }
            if !sameCoreExpr(old_units,a,sa.source,new_units,b,sb.source,locals,blocks,depth+1) { return false; }
            if sa.is_range && !sameCoreExpr(old_units,a,sa.end,new_units,b,sb.end,locals,blocks,depth+1) { return false; }
            let lmark=locals.items.len;
            var ok=true;
            if (sa.pattern==0)!=(sb.pattern==0) { ok=false; }
            else if sa.pattern!=0 { ok=samePattern(a,sa.pattern,b,sb.pattern,locals,0); }
            if ok { ok=sameCoreExpr(old_units,a,sa.body,new_units,b,sb.body,locals,blocks,depth+1); }
            locals.items.resize(lmark);
            return ok;
        },
        constructor_function,primitive_function=>{ return na.a==nb.a; },
        result_associated=>{
            if !core::sameFieldSymbol(a,na.b,b,nb.b) { return false; }
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1);
        },
        closure=>{
            let ca=a.closure(ia);
            let cb=b.closure(ib);
            if ca.parameter.inferred!=cb.parameter.inferred { return false; }
            if !core::sameCoreType(a,ca.function_type,b,cb.function_type,0) || !core::sameCoreType(a,ca.parameter.ty,b,cb.parameter.ty,0) { return false; }
            let caps_a=a.closureCaptures(ia);
            let caps_b=b.closureCaptures(ib);
            if caps_a.len!=caps_b.len { return false; }
            for i in 0..caps_a.len {
                let mapped,ok=lookupLocal(locals,caps_a[i]);
                if !ok || mapped!=caps_b[i] { return false; }
            }
            let lmark=locals.items.len;
            mapBind(locals,ca.parameter.binding,cb.parameter.binding);
            let ok=sameCoreExpr(old_units,a,ca.body,new_units,b,cb.body,locals,blocks,depth+1);
            locals.items.resize(lmark);
            return ok;
        },
        match_=>{
            let ma=a.matchInfo(ia);
            let mb=b.matchInfo(ib);
            if ma.statement!=mb.statement || ma.inputs.len!=mb.inputs.len || ma.arms.len!=mb.arms.len { return false; }
            let in_a=a.matchInputs(ia);
            let in_b=b.matchInputs(ib);
            for i in 0..in_a.len {
                if !sameCoreExpr(old_units,a,in_a[i],new_units,b,in_b[i],locals,blocks,depth+1) { return false; }
            }
            let arms_a=a.matchArms(ia);
            let arms_b=b.matchArms(ib);
            let merges_a=a.branchMerges(ia);
            let merges_b=b.branchMerges(ib);
            if merges_a.len!=merges_b.len { return false; }
            if merges_a.len!=0 && arms_a.len!=2 { return false; }
            for i in 0..arms_a.len {
                let arm_a=arms_a[i];
                let arm_b=arms_b[i];
                if arm_a.rows.len!=arm_b.rows.len || (arm_a.guard_==0)!=(arm_b.guard_==0) { return false; }
                let rows_a=a.armRows(arm_a);
                let rows_b=b.armRows(arm_b);
                let lmark=locals.items.len;
                for ri in 0..rows_a.len {
                    let pa=a.rowPatterns(rows_a[ri]);
                    let pb=b.rowPatterns(rows_b[ri]);
                    if pa.len!=pb.len { locals.items.resize(lmark); return false; }
                    for pi in 0..pa.len {
                        if !samePattern(a,pa[pi],b,pb[pi],locals,0) { locals.items.resize(lmark); return false; }
                    }
                }
                if arm_a.guard_!=0 && !sameCoreExpr(old_units,a,arm_a.guard_,new_units,b,arm_b.guard_,locals,blocks,depth+1) {
                    locals.items.resize(lmark); return false;
                }
                var ok=sameCoreExpr(old_units,a,arm_a.body,new_units,b,arm_b.body,locals,blocks,depth+1);
                if ok && merges_a.len!=0 {
                    for mi in 0..merges_a.len {
                        var oa=merges_a[mi].else_binding;
                        var ob=merges_b[mi].else_binding;
                        if i==0 { oa=merges_a[mi].then_binding; ob=merges_b[mi].then_binding; }
                        let mapped,found=lookupLocal(locals,oa);
                        if !found || mapped!=ob { ok=false; break; }
                    }
                }
                locals.items.resize(lmark);
                if !ok { return false; }
            }
            for mi in 0..merges_a.len { mapBind(locals,merges_a[mi].result,merges_b[mi].result); }
            return true;
        },
        loop_=>{
            let la=a.loopInfo(ia);
            let lb=b.loopInfo(ib);
            if la.kind!=lb.kind || la.can_exit!=lb.can_exit || la.carries.len!=lb.carries.len { return false; }
            if !sameCoreExpr(old_units,a,la.first,new_units,b,lb.first,locals,blocks,depth+1) { return false; }
            if !sameCoreExpr(old_units,a,la.end,new_units,b,lb.end,locals,blocks,depth+1) { return false; }
            let lmark=locals.items.len;
            let bmark=blocks.items.len;
            mapBind(blocks,ia,ib);
            if (la.pattern==0)!=(lb.pattern==0) { locals.items.resize(lmark); blocks.items.resize(bmark); return false; }
            if la.pattern!=0 && !samePattern(a,la.pattern,b,lb.pattern,locals,0) { locals.items.resize(lmark); blocks.items.resize(bmark); return false; }
            let ca=a.loopCarries(ia);
            let cb=b.loopCarries(ib);
            for i in 0..ca.len {
                let mapped_in,ok_in=lookupLocal(locals,ca[i].incoming);
                if !ok_in || mapped_in!=cb[i].incoming { locals.items.resize(lmark); blocks.items.resize(bmark); return false; }
                mapBind(locals,ca[i].iteration,cb[i].iteration);
            }
            let ok=sameCoreExpr(old_units,a,la.body,new_units,b,lb.body,locals,blocks,depth+1);
            if ok {
                for i in 0..ca.len {
                    let mapped_be,ok_be=lookupLocal(locals,ca[i].backedge);
                    if !ok_be || mapped_be!=cb[i].backedge { locals.items.resize(lmark); blocks.items.resize(bmark); return false; }
                }
            }
            locals.items.resize(lmark);
            blocks.items.resize(bmark);
            if !ok { return false; }
            for i in 0..ca.len { mapBind(locals,ca[i].outgoing,cb[i].outgoing); }
            return true;
        },
        break_=>{
            let mapped,ok=lookupLocal(blocks,na.a);
            if !ok || mapped!=nb.a { return false; }
            let ca=a.breakValues(ia);
            let cb=b.breakValues(ib);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        associated=>{
            if na.c!=0 || nb.c!=0 {
                if !core::sameFieldSymbol(a,na.c,b,nb.c) { return false; }
            }
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
        },
        type_constructor=>{ return na.a==nb.a && na.b==nb.b && na.c==nb.c; },
        type_same=>{
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
        },
        operation_value=>{
            let oa=a.operationValue(ia);
            let ob=b.operationValue(ib);
            if oa.identity!=ob.identity || oa.instance!=ob.instance || oa.arguments.len!=ob.arguments.len { return false; }
            if !core::sameCoreType(a,oa.signature,b,ob.signature,0) || !core::sameCoreType(a,oa.witness_result,b,ob.witness_result,0) { return false; }
            if !sameCoreExpr(old_units,a,oa.witness,new_units,b,ob.witness,locals,blocks,depth+1) { return false; }
            if !sameCoreExpr(old_units,a,oa.capability,new_units,b,ob.capability,locals,blocks,depth+1) { return false; }
            let aa=a.operationValueArguments(ia);
            let bb=b.operationValueArguments(ib);
            for i in 0..aa.len { if !core::sameCoreType(a,aa[i],b,bb[i],0) { return false; } }
            return true;
        },
        flat_op=>{
            if na.c!=nb.c { return false; }
            if na.c==core::flat_op_kernel_handle || na.c==core::flat_op_process_handle { return na.a==nb.a; }
            return core::sameCoreType(a,na.b,b,nb.b,0) && sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1);
        },
        with_handle=>{
            if !sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) { return false; }
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        contract_method=>{
            if na.a!=nb.a { return false; }
            let ca=a.children(ia);
            let cb=b.children(ib);
            if ca.len!=cb.len { return false; }
            for i in 0..ca.len {
                if !sameCoreExpr(old_units,a,ca[i],new_units,b,cb[i],locals,blocks,depth+1) { return false; }
            }
            return true;
        },
        effect_provider=>{
            if na.c!=nb.c { return false; }
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1);
        },
        state_provider=>{
            return sameCoreExpr(old_units,a,na.a,new_units,b,nb.a,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.b,new_units,b,nb.b,locals,blocks,depth+1) &&
                   sameCoreExpr(old_units,a,na.c,new_units,b,nb.c,locals,blocks,depth+1);
        },
        // Any complex or uncommon form conservatively marks the body as changed.
        _=>{ return false; },
    }
}

fn sameBodyShape(old_units:const Core[:],a:const Core&,ob:core::Body,new_units:const Core[:],b:const Core&,nb:core::Body)->bool {
    if ob.scheme.variables.len!=nb.scheme.variables.len || ob.scheme.obligations.len!=nb.scheme.obligations.len { return false; }
    var locals=LocalMap{};
    var blocks=LocalMap{};
    let pa=a.bodyParameters(ob);
    let pb=b.bodyParameters(nb);
    if pa.len!=pb.len { return false; }
    for i in 0..pa.len { mapBind(locals,pa[i].binding,pb[i].binding); }
    return sameCoreExpr(old_units,a,ob.root,new_units,b,nb.root,locals,blocks,0);
}

fn findEditedBindings(old_units:const Core[:],new_units:const Core[:],unit:u32,edited:u32[>..<]&,spliced:bool)->bool {
    let a .= old_units[unit-1];
    let b .= new_units[unit-1];
    if a.unit!=b.unit || a.bodies.len!=b.bodies.len || a.diagnostics.len!=0 || b.diagnostics.len!=0 { return false; }
    if a.nominals.len!=b.nominals.len || a.constructors.len!=b.constructors.len ||
       a.contracts.len!=b.contracts.len || a.contract_members.len!=b.contract_members.len ||
       a.implementations.len!=b.implementations.len || a.implementation_members.len!=b.implementation_members.len ||
       a.member_templates.len!=b.member_templates.len || a.associated.len!=b.associated.len ||
       a.primitives.len!=b.primitives.len || a.operation_names.len!=b.operation_names.len ||
       a.type_tags.len!=b.type_tags.len || a.invariants.len!=b.invariants.len || a.tag_calls.len!=b.tag_calls.len ||
       a.sparks.len!=b.sparks.len || a.kernels.len!=b.kernels.len || a.processes.len!=b.processes.len {
        return false;
    }
    for i in 0..a.nominals.len {
        if a.nominals[i].identity!=b.nominals[i].identity || a.nominals[i].constructors.len!=b.nominals[i].constructors.len { return false; }
    }
    for i in 0..a.constructors.len {
        let ca=a.constructors[i]; let cb=b.constructors[i];
        if ca.tag!=cb.tag || ca.nominal!=cb.nominal || !core::sameFieldSymbol(a,ca.name,b,cb.name) { return false; }
        if !core::sameCoreType(a,ca.payload,b,cb.payload,0) || !core::sameCoreType(a,ca.scheme.root,b,cb.scheme.root,0) { return false; }
    }
    for i in 0..a.associated.len {
        let aa=a.associated[i]; let ab=b.associated[i];
        if aa.identity!=ab.identity || aa.operator!=ab.operator || resolveRef(old_units,a,aa.target)!=resolveRef(new_units,b,ab.target) { return false; }
        if (aa.member!=0 || ab.member!=0) && !core::sameFieldSymbol(a,aa.member,b,ab.member) { return false; }
    }
    if a.primitives!=b.primitives || a.operation_names!=b.operation_names || a.type_tags!=b.type_tags || a.invariants!=b.invariants || a.tag_calls!=b.tag_calls { return false; }
    if a.contracts.len!=0 && (a.contracts!=b.contracts || a.contract_members!=b.contract_members) { return false; }
    if a.implementations.len!=0 && (!squid_reuse_body_shape::same___reuse_principal_interface_Implementation(a.implementations,b.implementations) || a.implementation_members!=b.implementation_members || a.member_templates!=b.member_templates) { return false; }

    // Check every global binding keeps its ID, metadata and structural type.
    // External bindings can shift indices when an edited function adds/removes
    // locals before a lazily-imported callee; sameCoreExpr resolves through them.
    for ob,bi in a.bindings {
        if ob.kind!=iface::Kind.global { continue; }
        if bi>=b.bindings.len { return false; }
        let nb=b.bindings[bi];
        if ob.kind!=nb.kind || ob.private!=nb.private || ob.body_id!=nb.body_id ||
           ob.capability_parameters!=nb.capability_parameters || ob.has_explicit!=nb.has_explicit { return false; }
        if !(spliced && ob.ty==nb.ty) && !core::sameCoreType(a,ob.ty,b,nb.ty,0) { return false; }
    }
    for nb,bi in b.bindings {
        if nb.kind!=iface::Kind.global { continue; }
        if bi>=a.bindings.len || a.bindings[bi].kind!=nb.kind { return false; }
    }

    // Check every body header and classify which bodies changed structurally.
    for bi in 1..a.bodies.len {
        let ob=a.bodies[bi];
        let nb=b.bodies[bi];
        if ob.binding!=nb.binding || ob.exported!=nb.exported || ob.runtime!=nb.runtime || ob.is_function!=nb.is_function || ob.is_kernel!=nb.is_kernel { return false; }
        if a.name(ob.declaration_name)!=b.name(nb.declaration_name) || a.name(ob.export_name)!=b.name(nb.export_name) { return false; }
        // The splice preserves all existing expression and parameter IDs.
        if spliced && ob.root==nb.root && ob.parameters==nb.parameters {continue;}
        let pa=a.bodyParameters(ob);
        let pb=b.bodyParameters(nb);
        if pa.len!=pb.len { return false; }
        for pi in 0..pa.len {
            if pa[pi].inferred!=pb[pi].inferred || !core::sameCoreType(a,pa[pi].ty,b,pb[pi].ty,0) { return false; }
        }
        if !sameBodyShape(old_units,a,ob,new_units,b,nb) {
            if ob.exported && !ob.is_function { return false; }
            edited.push(ob.binding);
            if edited.len>16 { return false; }
        }
    }
    return true;
}

fn containsU32(list:const u32[:],value:u32)->bool {
    for item in list { if item==value { return true; } }
    return false;
}

fn hasStagedUnit(sites:const reloc::Site[:],unit:u32)->bool {
    for site in sites {
        if site.offset==-1 && site.unit==unit { return true; }
    }
    return false;
}

// A storage walk contains the complete transitive set of callees, including
// recursive peers. Invalidate before any consumer runs. Failed speculation
// discards the arena, including any summaries published by that attempt.
fn invalidateStorage(s:emit::State&,unit:u32,edited:const u32[:],dirty:const u8[:],imports:i64)->i64 {
    let before=s.storage_count;
    var keep:i64=0;
    for i in 0..before {
        let summary=s.storage_summaries[i];
        if summary.instance>=s.instances.len {continue;}
        let instance=s.instances[summary.instance];
        if instance.function<imports || instance.function-imports>=dirty.len {continue;}
        var affected=dirty[instance.function-imports]!=0;
        for j in 0..summary.count {
            let target=summary.targets[j];
            if target.unit==unit && containsU32(edited,target.binding) {affected=true;break;}
        }
        if !affected {
            if keep!=i {s.storage_summaries[keep]=summary;}
            keep+=1;
        }
    }
    s.storage_count=keep;
    return before-keep;
}

fn sameUnitCallCounts(old_units:const Core[:],old_m:const Module&,new_units:const Core[:],m:const Module&)->bool {
    var counts=emit::U64Map{};
    var distinct:u64[>..<]=[];
    for node,nid in old_m.nodes {
        if node.tag!=core::Tag.call && node.tag!=core::Tag.reference { continue; }
        let ref=if node.tag==core::Tag.call { old_m.calls[node.a].target } else { old_m.reference(nid as u32) };
        if ref.binding==0 { continue; }
        if ref.unit==0 {
            if (ref.binding as i64)>=old_m.bindings.len { continue; }
            let kind=old_m.bindings[ref.binding].kind;
            if kind==iface::Kind.local || kind==iface::Kind.parameter { continue; }
        }
        let resolved=resolveRef(old_units,old_m,ref);
        if resolved.binding==0 || resolved.unit==0 || (resolved.unit as i64)>old_units.len { continue; }
        let owner .= old_units[resolved.unit-1];
        let body .= owner.body(resolved.binding);
        if !body || !body.is_function || body.root==0 { continue; }
        let k=emit::key64(resolved.unit,resolved.binding);
        let prev,found=counts.get(k);
        if !found { distinct.push(k); }
        counts.put(k,prev+1);
    }
    for node,nid in m.nodes {
        if node.tag!=core::Tag.call && node.tag!=core::Tag.reference { continue; }
        let ref=if node.tag==core::Tag.call { m.calls[node.a].target } else { m.reference(nid as u32) };
        if ref.binding==0 { continue; }
        if ref.unit==0 {
            if (ref.binding as i64)>=m.bindings.len { continue; }
            let kind=m.bindings[ref.binding].kind;
            if kind==iface::Kind.local || kind==iface::Kind.parameter { continue; }
        }
        let resolved=resolveRef(new_units,m,ref);
        if resolved.binding==0 || resolved.unit==0 || (resolved.unit as i64)>new_units.len { continue; }
        let owner .= new_units[resolved.unit-1];
        let body .= owner.body(resolved.binding);
        if !body || !body.is_function || body.root==0 { continue; }
        let k=emit::key64(resolved.unit,resolved.binding);
        let prev,found=counts.get(k);
        if !found || prev==0 { return false; }
        counts.put(k,prev-1);
    }
    for k in distinct {
        let rem,_=counts.get(k);
        if rem!=0 { return false; }
    }
    return true;
}

fn replayEdits(inputs:Match,image:const Image&,previous:const Prepared&,next:const Prepared&,replay:Replay&,out_bytes:u8[:]&,pending:reloc::Snapshot&)->bool {
    if !replay.valid || image.bytes.len==0 { return false; }
    if previous.entry!=next.entry || previous.units.len!=next.units.len { return false; }
    var differing:u32[>..<]=[];
    for unit,i in next.units {
        if next.borrowed[i] { continue; }
        if previous.paths[i]!=next.paths[i] { return false; }
        if sameUnit(previous.units[i],unit) { continue; }
        differing.push(unit.unit);
    }
    if differing.len==0 { return false; }
    var changed_unit:u32=0;
    if differing.len==1 {
        changed_unit=differing[0];
    } else {
        for cand in differing {
            var all_importers=true;
            for other_u in differing {
                if other_u==cand { continue; }
                if !sameImporter(previous.units,next.units,(other_u-1) as i64,cand) { all_importers=false; break; }
            }
            if all_importers { changed_unit=cand; break; }
        }
    }
    if changed_unit==0 { return false; }
    if hasStagedUnit(image.layout.sites,changed_unit) { return false; }
    let is_spliced=next.spliced_unit==changed_unit;
    var edited:u32[>..<]=[];
    if !findEditedBindings(previous.units,next.units,changed_unit,edited,is_spliced) { return false; }

    let m .= next.units[changed_unit-1];
    let old_m .= previous.units[changed_unit-1];
    if !sameUnitCallCounts(previous.units,old_m,next.units,m) { return false; }
    let s .= replay.state;
    let w .= replay.module;
    // Export wrappers and runtime globals belong to the image prefix. An
    // edit that adds or removes a response allocation site needs fresh wrappers.
    if changed_unit==next.entry && !s.rt_has_fork && !s.rt_has_persistent && w.imports.len==0 {
        for binding in edited {
            let before .= old_m.body(binding);
            let after .= m.body(binding);
            if before && after &&
                (squid_direct_function::responseAllocationSite(old_m,before)!=0)!=
                (squid_direct_function::responseAllocationSite(m,after)!=0) { return false; }
        }
    }
    // An edit can bring a function under a fork, or out of one, without
    // changing the function itself.
    if s.rt_has_fork {
        let digest=squid_direct_fork_reach::analyze(next.units,s.fork_free);
        if digest!=s.fork_free_digest { return false; }
    }
    // The runtime depends on whether a worker of a parallel spark creates arrays.
    if s.par_storage { return false; }
    wasm::setParallelStorage(false);
    s.leaving_closures.clear();
    squid_direct_leaving_closures::analyze(next.units,s.leaving_closures);
    let instances=s.instances.len;
    let functions=w.functions.len;

    // A closure-specialized instance consumes its argument's body even when
    // there is no ordinary call edge. Feed those dependencies into the same
    // reverse walk as inlining. Only validated coordinates may be reused.
    let stable=inputs!=Match.incompatible;
    if !stable {
        // Structural replay has no mapping for function-valued data, handler
        // evidence or storage targets. Rebuild their consumers together.
        if s.storage_count!=0 || s.ls_nodes.count!=0 || s.call_specs.len!=0 ||
           old_m.handle_effects.len!=0 || m.handle_effects.len!=0 {return false;}
        for inst in s.instances {
            if inst.key.evidence_context!=0 {return false;}
        }
    } else {
        for inst,index in s.instances {
            let key=inst.key;
            if key.kind!=emit::InstanceKind.named || key.parent==0 {continue;}
            if key.parent>s.call_specs.len {return false;}
            let cs .= s.call_specs[key.parent-1];
            // The private ABI depends on both the consumer proof and the
            // handler closure. Recheck both before reusing either body.
            if cs.threaded.unit!=0 && (key.unit==changed_unit || cs.threaded.unit==changed_unit) {return false;}
            for si in 0..cs.len {
                let slot=cs.slots[si];
                if slot.unit!=changed_unit {continue;}
                if slot.kind==1 && containsU32(edited[..],slot.id) {
                    emit::recordInlineEdge(s,emit::key64(changed_unit,slot.id),index as u32);
                }
            }
        }
    }

    // Collect named & partial instances of edited bindings plus transitive callers that inlined them.
    var to_replay:u32[>..<]=[];
    var skip_fn:u8[>..<]=[];
    for i in 0..functions { skip_fn.push(0); }
    for index in 0..instances {
        let item=s.instances[index];
        if (item.key.kind==emit::InstanceKind.named || item.key.kind==emit::InstanceKind.partial) &&
           item.key.unit==changed_unit && containsU32(edited[..],item.key.id) {
            to_replay.push(index as u32);
            skip_fn[item.function-w.imports.len]=1;
        }
    }
    var inl_queue:u64[>..<]=[];
    for eb in edited {
        let ck=emit::key64(changed_unit,eb);
        let _,in_rodata=s.rodata_map.get(ck);
        if in_rodata { return false; }
        let _,was_inlined=s.inlined_callees.get(ck);
        if was_inlined { inl_queue.push(ck); }
    }
    var iq:i64=0;
    while iq<inl_queue.len {
        let ck=inl_queue[iq];
        iq+=1;
        let head,found_head=s.inline_edge_head.get(ck);
        if !found_head || head==0 { return false; }
        var walk=head;
        while walk!=0 {
            let edge=s.inline_edges[(walk-1) as i64];
            walk=edge.next;
            if edge.caller_inst==0xffffffff || (edge.caller_inst as i64)>=instances { return false; }
            // Walk up enclosing lambda parents to the owning named/partial instance.
            var target_inst=edge.caller_inst;
            var steps:i64=0;
            while s.instances[target_inst].key.kind==emit::InstanceKind.lambda && steps<32 {
                let p=s.instances[target_inst].key.parent;
                if (p as i64)>=instances { break; }
                target_inst=p;
                steps+=1;
            }
            let caller=s.instances[target_inst];
            if caller.key.kind!=emit::InstanceKind.named && caller.key.kind!=emit::InstanceKind.partial { return false; }
            if !containsU32(to_replay[..],target_inst) {
                to_replay.push(target_inst);
                skip_fn[caller.function-w.imports.len]=1;
                if to_replay.len>32 { return false; }
                if caller.key.kind==emit::InstanceKind.named {
                    let cck=emit::key64(caller.key.unit,caller.key.id);
                    let _,c_inlined=s.inlined_callees.get(cck);
                    if c_inlined {
                        var seen_ck=false;
                        for prev_ck in inl_queue { if prev_ck==cck { seen_ck=true; break; } }
                        if !seen_ck { inl_queue.push(cck); }
                    }
                }
            }
        }
    }

    // Collect full descendant lambda tree of `to_replay` (supports nested curried lambdas).
    var replay_child_lambdas:u32[>..<]=[];
    for index in 0..instances {
        let item=s.instances[index];
        if item.key.kind==emit::InstanceKind.lambda && containsU32(to_replay[..],item.key.parent) {
            replay_child_lambdas.push(index as u32);
            skip_fn[item.function-w.imports.len]=1;
        }
    }
    var lam_scan:i64=0;
    while lam_scan<replay_child_lambdas.len {
        let parent_lam=replay_child_lambdas[lam_scan];
        lam_scan+=1;
        for index in 0..instances {
            let item=s.instances[index];
            if item.key.kind==emit::InstanceKind.lambda && item.key.parent==parent_lam && !containsU32(replay_child_lambdas[..],index as u32) {
                if replay_child_lambdas.len>=64 { return false; }
                replay_child_lambdas.push(index as u32);
                skip_fn[item.function-w.imports.len]=1;
            }
        }
    }
    // Reject pool/primitive instances of edited bindings, or unrelated lambdas in
    // `changed_unit` whose Core node IDs may have shifted when not selectively spliced.
    for index in 0..instances {
        let item=s.instances[index];
        if item.key.unit!=changed_unit { continue; }
        if item.key.kind==emit::InstanceKind.pool ||
           (item.key.kind==emit::InstanceKind.primitive && (item.key.id & 0x80000000)==0) {
            if containsU32(edited[..],item.key.id) { return false; }
        } else if item.key.kind==emit::InstanceKind.lambda && !containsU32(replay_child_lambdas[..],index as u32) {
            if !is_spliced && ((item.key.id as i64)>=old_m.nodes.len || (item.key.id as i64)>=m.nodes.len || old_m.nodes[item.key.id].tag!=m.nodes[item.key.id].tag) {
                return false;
            }
        }
    }
    // Check whether any specialized closure depends on an edited named function or lambda.
    for cs in s.call_specs {
        for si in 0..(cs.len as i64) {
            let slot=cs.slots[si];
            if slot.unit!=changed_unit { continue; }
            if slot.kind!=1 {
                var hits_replayed_lam=false;
                for lam in replay_child_lambdas {
                    if s.instances[lam].key.unit==changed_unit && s.instances[lam].key.id==slot.id {
                        hits_replayed_lam=true; break;
                    }
                }
                if !is_spliced || hits_replayed_lam || (slot.id as i64)>=old_m.nodes.len || (slot.id as i64)>=m.nodes.len {
                    return false;
                }
            }
        }
    }

    if to_replay.len>32 {return false;}
    s.reuse_analysis=stable && s.ls_ready;
    s.storage_invalidated=0;
    s.storage_walks=0;
    s.replayed_instances=to_replay.len+replay_child_lambdas.len;
    if inputs==Match.operators {
        s.storage_invalidated=invalidateStorage(s,changed_unit,edited[..],skip_fn[..],w.imports.len);
    }
    s.storage_hits=0;
    // If no edited binding has any emitted instance, the Wasm bytes are unchanged!
    if to_replay.len==0 {
        replay.types.units=next.catalog_owner.mutable(next.units);
        replay.types.resetClosedUnit(changed_unit);
        s.resetUnitCaches(changed_unit);
        var drop_unit:u32=0;
        if old_m.nodes.len!=m.nodes.len { drop_unit=changed_unit; }
        var bytes:u8[>..<]=[];
        reloc::beginReplay(image.layout.body_sites,skip_fn[..],drop_unit);
        wasm::assemble(w,bytes);
        pending=reloc::finish();
        out_bytes=squid_reuse_dependency_consumer::ownBytes(bytes[..]);
        return true;
    }

    // Snapshot prior inlining eligibility masks for edited bindings before
    // resetting unit caches so we can detect if an out-of-line function shrunk
    // into eligibility and would now inline into un-replayed callers. Compute
    // uncached masks against `previous.units` so callers that bailed before
    // `canInlineTarget` (e.g. max inline depth or parallel emit) do not
    // look newly eligible on literal-only edits.
    var old_inline_masks:u8[16]=[0; 16];
    let old_uid=(changed_unit-1) as i64;
    var prev_g=emit::Generator{types:replay.types,module:w,s:s,units:previous.units};
    for eb,ei in edited {
        if ei>=16 { break; }
        let eb_body .= old_m.body(eb);
        if !eb_body || !eb_body.is_function || eb_body.exported { continue; }
        let _=squid_direct_function::canInlineTarget(prev_g,core::BindingRef{unit:changed_unit,binding:eb, ..},0);
        if old_uid<s.inline_ok_base.len && s.inline_ok_base[old_uid]!=0xffffffff {
            let obase=s.inline_ok_base[old_uid] as i64;
            if obase+(eb as i64)<s.inline_ok_vals.len {
                old_inline_masks[ei]=s.inline_ok_vals[obase+(eb as i64)];
            }
        }
    }

    // Speculative replay mutates retained state; invalidate until verified.
    replay.valid=false;
    replay.types.units=next.catalog_owner.mutable(next.units);
    replay.types.resetClosedUnit(changed_unit);
    replay.types.nominal_positions.clear();
    s.resetUnitCaches(changed_unit);
    s.track_deps=true;
    s.replaying=true;
    s.dep_match=true;
    let sections=[w.signatures.len,w.imports.len,w.table.len,w.globals.len,w.exports.len,w.data.len,w.customs.len];
    let traps_before=s.traps.len;
    var drop_unit:u32=0;
    if old_m.nodes.len!=m.nodes.len { drop_unit=changed_unit; }
    reloc::beginReplay(image.layout.body_sites,skip_fn[..],drop_unit);

    var g=emit::Generator{types:replay.types,module:w,s:s,units:next.units};
    if s.par_dispatch_import!=0xffffffff && squid_direct_function::needsParallelStorage(g) {
        s.replaying=false;
        reloc::abortReplay();
        return false;
    }
    for eb,ei in edited {
        if ei>=16 { break; }
        let eb_body .= m.body(eb);
        if !eb_body || !eb_body.is_function || eb_body.exported { continue; }
        let _=squid_direct_function::canInlineTarget(g,core::BindingRef{unit:changed_unit,binding:eb, ..},0);
        var new_mask:u8=0;
        if old_uid<s.inline_ok_base.len && s.inline_ok_base[old_uid]!=0xffffffff {
            let nbase=s.inline_ok_base[old_uid] as i64;
            if nbase+(eb as i64)<s.inline_ok_vals.len { new_mask=s.inline_ok_vals[nbase+(eb as i64)]; }
        }
        let prev_mask=old_inline_masks[ei];
        let gained_tier=(new_mask & ~prev_mask & 0x0f)!=0;
        let denied_wide=(prev_mask & 0x40)!=0 && (prev_mask & 0x20)==0;
        if gained_tier || denied_wide {
            s.replaying=false;
            reloc::abortReplay();
            return false;
        }
    }
    var lam_worklist:u32[64]=[0; 64];
    for id in to_replay {
        let item=s.instances[id];
        if item.key.kind==emit::InstanceKind.named {
            let um .= next.units[item.key.unit-1];
            let body .= um.body(item.key.id);
            if !body { s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false; }
            var env=wasmty::Env{};
            g.types.match_(um,um.binding(item.key.id).ty,item.key.ty,env);
            // Match the same effect variables used by namedWithSpec.
            if item.key.parent!=0 {
                let cs .= s.call_specs[item.key.parent-1];
                for ei in 0..cs.effect_vars_len {
                    g.types.match_(um,cs.effect_var_ids[ei],cs.effect_var_tys[ei],env);
                }
            }
            if emit::solveObligationsPublic(g,um,body.scheme.obligations,env)!=wasmty::Error.none {
                s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false;
            }
            s.instances[id].env=env;
        }
        s.replay_lambdas_len=0;
        s.replay_lambda_pos=0;
        s.replay_lambda_queue_len=0;
        s.replay_trap_pos=0;
        for lam in replay_child_lambdas {
            if s.instances[lam].key.parent==id {
                if s.replay_lambdas_len>=32 {
                    s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false;
                }
                s.replay_lambdas[s.replay_lambdas_len]=lam;
                s.replay_lambdas_len+=1;
            }
        }
        s.instances[id].inferring=item.was_inferred;
        let err=squid_direct_function::emitInstance(g,id);
        s.instances[id].inferring=false;
        if err!=wasmty::Error.none || s.instances[id].result!=item.result || s.replay_lambda_pos!=s.replay_lambdas_len {
            s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false;
        }
        var lw_len:i64=0;
        for li in 0..s.replay_lambda_queue_len {
            if lw_len>=64 { s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false; }
            lam_worklist[lw_len]=s.replay_lambda_queue[li];
            lw_len+=1;
        }
        var lw_pos:i64=0;
        while lw_pos<lw_len {
            let lam=lam_worklist[lw_pos];
            lw_pos+=1;
            s.replay_lambdas_len=0;
            s.replay_lambda_pos=0;
            s.replay_lambda_queue_len=0;
            s.replay_trap_pos=0;
            for child_lam in replay_child_lambdas {
                if s.instances[child_lam].key.parent==lam {
                    if s.replay_lambdas_len>=32 {
                        s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false;
                    }
                    s.replay_lambdas[s.replay_lambdas_len]=child_lam;
                    s.replay_lambdas_len+=1;
                }
            }
            let litem=s.instances[lam];
            s.instances[lam].inferring=litem.was_inferred;
            let lerr=squid_direct_function::emitInstance(g,lam);
            s.instances[lam].inferring=false;
            if lerr!=wasmty::Error.none || s.instances[lam].result!=litem.result || s.replay_lambda_pos!=s.replay_lambdas_len {
                s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false;
            }
            for li in 0..s.replay_lambda_queue_len {
                if lw_len>=64 { s.replaying=false; s.replay_lambdas_len=0; s.replay_lambda_queue_len=0; reloc::abortReplay(); return false; }
                lam_worklist[lw_len]=s.replay_lambda_queue[li];
                lw_len+=1;
            }
        }
        s.replay_lambdas_len=0;
        s.replay_lambda_pos=0;
        s.replay_lambda_queue_len=0;
    }
    s.replaying=false;
    if s.has_failure || s.failures.len!=0 || !s.dep_match {
        reloc::abortReplay();
        return false;
    }
    if instances!=s.instances.len || functions!=w.functions.len || s.traps.len!=traps_before ||
       sections!=[w.signatures.len,w.imports.len,w.table.len,w.globals.len,w.exports.len,w.data.len,w.customs.len] {
        reloc::abortReplay();
        return false;
    }
    var bytes:u8[>..<]=[];
    wasm::assemble(w,bytes);
    pending=reloc::finish();
    if hasStagedUnit(pending.sites,changed_unit) {
        pending.deinit();
        return false;
    }
    out_bytes=squid_reuse_dependency_consumer::ownBytes(bytes[..]);
    replay.valid=true;
    return true;
}

fn finishTracked(prepared:const Prepared&,replay:Replay&,built:squid_direct::Result,bytes:const u8[:],message:const u8[:])->Emission,squid_error::Error {
    var compiled=squid_reuse_dependency_consumer::Compiled{};
    if built.failed {
        compiled=squid_reuse_dependency_consumer::Compiled{
            failed:true,
            diagnostic:squid_compile::Diagnostic{unit:built.unit,span:built.span,code:built.code},
            message:squid_reuse_dependency_consumer::ownBytes(message),
            emitted_functions:built.emitted_functions,..
        };
    } else {
        compiled=squid_reuse_dependency_consumer::Compiled{
            bytes:squid_reuse_dependency_consumer::ownBytes(bytes),
            emitted_functions:built.emitted_functions,
            sparks_vectorized:built.sparks_vectorized,
            sparks_scalar_fallback:built.sparks_scalar_fallback,
            staged_dep_units_valid:built.staged_dep_units_valid,
            staged_dep_units:squid_reuse_dependency_consumer::ownU32s(replay.state.staged_dep_units[..]),
            staged_value_digest:built.staged_value_digest,..
        };
        replay.valid=true;
    }
    var result=Emission{
        result:squid_reuse_dependency_consumer::Result{compiled:compiled,stats:prepared.stats,..},
        source_bytes:prepared.source_bytes,
        fresh_modules:prepared.units.len-prepared.cachedCount(),
        cached_modules:prepared.cachedCount()
    };
    if compiled.failed {
        let unit=compiled.diagnostic.unit;
        if unit==0 || unit>prepared.paths.len { result.deinit(); return Emission{},squid_error::Error.invalid_unit; }
        result.diagnostic_filename=squid_support::some(squid_reuse_partial_dependency::copyResultBytes(prepared.paths[unit-1]));
    }
    return result,squid_error::Error.none;
}
fn emitTrackedWithAnalysis(prepared:const Prepared&,replay:Replay&,pinfo:const squid_check_wire_schema::ProgramInfo&,build_inputs:i64)->Emission,squid_error::Error {
    assert(!replay.used);
    replay.used=true;
    replay.valid=false;
    let rooted_units=prepared.catalog_owner.mutable(prepared.units);
    replay.types.units=rooted_units;
    var bytes:u8[>..<]=[];
    var message:u8[>..<]=[];
    squid_direct_lambda_sets::setActivePreLss(prepared.pre_lss_token);
    let built=squid_direct::compileTrackedWithAnalysis(rooted_units,prepared.entry,replay.types,replay.module,replay.state,pinfo,bytes,message,build_inputs);
    squid_direct_lambda_sets::setActivePreLss(0);
    return finishTracked(prepared,replay,built,bytes[..],message[..]);
}
