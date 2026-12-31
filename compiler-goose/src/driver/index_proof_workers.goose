// Prove the units of a large project independently, on forked workers when
// the build allows them. The proven bits do not depend on the worker count.
namespace squid_index_proofs;
namespace core = squid_check_core;
namespace proven = squid_direct_proven;
import .index_proofs;
import .index_ranges;
import .index_histograms;
import .index_scans;
import check.core;
import direct.proven;
import phase_profile;
import support.native;

// Forking and joining costs a few milliseconds.
let parallel_proof_nodes: i64 = 16384;
let max_proof_workers: i64 = 16;
// The queue keeps a square bit matrix of its units.
let max_proof_units: i64 = 4096;

enum UnitProof { none, counting, scans, full }

fn code(proof: UnitProof) -> u32 {
    match proof {
        none => { return 0; },
        counting => { return 1; },
        scans => { return 2; },
        full => { return 3; },
    }
}

// The proofs of an earlier revision of the same project.
struct PriorProofs {
    // Units that hold the same Core as before, and so does every unit they name.
    same: const bool[:] = default<const bool[:]>(),
    kinds: const u32[:] = default<const u32[:]>(),
    sites: const u32[:] = default<const u32[:]>(),
}

// How the last build proved each unit. Empty after a small project.
var unit_kinds: u32[>..<] = [];
// Units of the last build that kept their earlier proofs.
var reused_units: u32 = 0;

struct ProofPlan {
    proofs: UnitProof[>..<]&,
    // Where each unit's bits begin, or -1.
    regions: i64[>..<]&,
    // Units whose bits a unit can read, at reads[start[i]..start[i+1]].
    start: i64[>..<]&,
    reads: u32[>..<]&,
    // Units that already hold their bits.
    reused: bool[>..<]&,
}

// Large projects keep local per-unit proofs within a budget spent in unit order.
fn planUnits(units: const Module[:], skip: const bool[:], proofs: UnitProof[>..<]&) -> u32 {
    var budget: i64 = 524288;
    var candidates: u32 = 0;
    for m, i in units {
        var proof = UnitProof.none;
        if skip[i] {
            if hasCountingPass(m) { proof = UnitProof.counting; }
        } else {
            let count = indexCandidates(m);
            let scans = hasFieldScan(m);
            candidates += count;
            if (count != 0 || scans) && m.nodes.len <= 65536 && m.nodes.len <= budget {
                budget -= m.nodes.len;
                proof = UnitProof.full;
            } else if scans { proof = UnitProof.scans; }
        }
        proofs.push(proof);
    }
    return candidates;
}

fn restoreProofs(plan: ProofPlan&, prior: const PriorProofs&) {
    for reused in plan.reused { if reused { reused_units++; } }
    if reused_units == 0 { return; }
    for at in 0..prior.sites.len / 2 {
        let unit = prior.sites[at * 2] - 1;
        if !plan.reused[unit] { continue; }
        let node, bits = proven::unpackSite(prior.sites[at * 2 + 1]);
        proven::bits[plan.regions[unit] + node] = bits;
    }
}

// A proof can follow calls into other units and use the accesses already
// proven there. It sees units with a smaller id only, as a pass in unit order would.
// Each unit that would read the same input as before keeps its earlier bits.
fn planReads(units: const Module[:], plan: ProofPlan&, prior: const PriorProofs&) {
    let known = prior.same.len == units.len && prior.kinds.len == units.len;
    for proof, i in plan.proofs {
        plan.reused.push(known && proof != UnitProof.none && prior.same[i] && prior.kinds[i] == proof.code());
    }
    var call_start: i64[>..<] = [];
    var calls: u32[>..<] = [];
    var mark: i64[>..<] = [];
    mark.resize(units.len, -1);
    for m, i in units {
        call_start.push(calls.len);
        for n, id in m.nodes {
            if n.tag != core::Tag.call { continue; }
            let target = referenceTarget(units, m, m.call(id as u32).target);
            if target.binding == 0 || target.unit == 0 || target.unit > units.len { continue; }
            let to = target.unit - 1;
            if to == i || mark[to] == i { continue; }
            mark[to] = i;
            calls.push(to);
        }
    }
    call_start.push(calls.len);
    for &value in mark { value = -1; }
    var pending: u32[>..<] = [];
    for i in 0..units.len {
        plan.start.push(plan.reads.len);
        if plan.proofs[i] != UnitProof.full { continue; }
        pending.clear();
        pending.push(i as u32);
        mark[i] = i;
        while pending.len != 0 {
            let from = pending[pending.len - 1];
            pending.resize(pending.len - 1, 0);
            for to in calls[call_start[from]..call_start[from + 1]] {
                if mark[to] == i { continue; }
                mark[to] = i;
                pending.push(to);
                if to >= i { continue; }
                // The budget can change how an unchanged unit is proven, or
                // leave it without proofs.
                if plan.reused[i] && prior.kinds[to] != plan.proofs[to].code() { plan.reused[i] = false; }
                if plan.proofs[to] != UnitProof.none { plan.reads.push(to); }
            }
        }
    }
    plan.start.push(plan.reads.len);
}

fn proveUnit(units: const Module[:], plan: const ProofPlan&, at: i64, pass: ProofPass&) {
    let m .= units[at];
    // Hide every unit this proof is not known to read, so that a missing
    // read cannot make the result depend on the schedule.
    for &offset in proven::unit_offsets { offset = -1; }
    for unit in plan.reads[plan.start[at]..plan.start[at + 1]] {
        proven::unit_offsets[unit] = plan.regions[unit];
    }
    proven::unit_offsets[at] = plan.regions[at];
    if plan.proofs[at] == UnitProof.full {
        let _, _ = checkUnit(units, m, pass);
        return;
    }
    var definitions: u32[>..<] = [];
    bindingDefinitions(m, definitions);
    if plan.proofs[at] == UnitProof.counting { proveHistogramWrites(units, m, definitions[..]); }
    else { proveFieldScans(units, m, definitions[..]); }
}

fn registerProofs(units: const Module[:], plan: const ProofPlan&, handle: u64) -> bool {
    var weight: u32[>..<] = [];
    weight.resize(units.len, 0);
    var at = units.len;
    while at > 0 {
        at--;
        let id = (at + 1) as u32;
        if plan.proofs[at] == UnitProof.none || plan.reused[at] {
            if !squid_native::persist_cached(handle, id) { return false; }
            continue;
        }
        // Longest path through the units that wait for this one.
        let path = min(4294967295 as i64, units[at].nodes.len + weight[at]) as u32;
        if !squid_native::persist_node(handle, id, path) { return false; }
        for unit in plan.reads[plan.start[at]..plan.start[at + 1]] { weight[unit] = max(weight[unit], path); }
    }
    for i in 0..units.len {
        if plan.reused[i] { continue; }
        for unit in plan.reads[plan.start[i]..plan.start[i + 1]] {
            if !squid_native::persist_edge(handle, (i + 1) as u32, unit + 1) { return false; }
        }
    }
    return true;
}

fn receiveProof(units: const Module[:], plan: const ProofPlan&, handle: u64, unit: i64) -> bool {
    return squid_native::persist_read(handle, (unit + 1) as u32, 1, proven::bits[plan.regions[unit]],
        units[unit].nodes.len as u64);
}

// Prove units until none remain. `held` marks the bits this process has.
fn runProofLane(units: const Module[:], plan: const ProofPlan&, handle: u64, pass: ProofPass&, held: bool[>..<]&) -> bool {
    loop {
        let claimed = squid_native::persist_claim(handle);
        if claimed <= 0 { return claimed == 0; }
        let at = claimed - 1;
        for unit in plan.reads[plan.start[at]..plan.start[at + 1]] {
            if held[unit] { continue; }
            if !receiveProof(units, plan, handle, unit) { return false; }
            held[unit] = true;
        }
        proveUnit(units, plan, at, pass);
        held[at] = true;
        // The bits release the units that wait for them. The second packet
        // completes the unit.
        let first: const u8& = proven::bits[plan.regions[at]];
        if !squid_native::persist_publish(handle, claimed as u32, 1, first, units[at].nodes.len as u64) ||
            !squid_native::persist_publish(handle, claimed as u32, 2, first, 1) { return false; }
    }
}

fn proveOnWorkers(units: const Module[:], plan: const ProofPlan&, pass: ProofPass&, width: i64) -> bool {
    let handle = squid_native::persist_open(units.len as u32);
    if handle == 0 { return false; }
    if !registerProofs(units, plan, handle) {
        squid_native::persist_close(handle);
        return false;
    }
    squid_native::persist_set_workers(handle, width as u32);
    var held: bool[>..<] = [];
    for reused in plan.reused { held.push(reused); }
    var pids: i64[16] = [0; 16];
    for lane in 1..width {
        let pid = squid_native::fork_process();
        if pid == 0 {
            squid_phase_profile::installTrace(null);
            if !runProofLane(units, plan, handle, pass, held) {
                squid_native::persist_fail(handle);
                squid_native::job_exit(1);
            }
            squid_native::job_exit(0);
        }
        pids[lane] = pid;
    }
    var valid = runProofLane(units, plan, handle, pass, held);
    if !valid { squid_native::persist_fail(handle); }
    for pid in pids {
        if pid <= 0 { continue; }
        if !valid { squid_native::persist_kill_child(pid as u32); }
        if !squid_native::wait_success(pid as u32) { valid = false; }
    }
    if valid {
        for i in 0..units.len {
            if plan.proofs[i] == UnitProof.none || held[i] { continue; }
            if !receiveProof(units, plan, handle, i) { valid = false; break; }
        }
    }
    squid_native::persist_close(handle);
    return valid;
}

// Returns the number of accesses to prove and the processes that worked on them.
fn proveUnits(units: const Module[:], skip: const bool[:], workers: i64, prior: const PriorProofs&) -> u32, u32 {
    var proofs: UnitProof[>..<] = [];
    var regions: i64[>..<] = [];
    var start: i64[>..<] = [];
    var reads: u32[>..<] = [];
    var reused: bool[>..<] = [];
    var plan = ProofPlan {proofs, regions, start, reads, reused};
    let candidates = planUnits(units, skip, proofs);
    for proof in proofs { unit_kinds.push(proof.code()); }
    for m, i in units {
        assert(m.unit == i + 1);
        var region: i64 = -1;
        if proofs[i] != UnitProof.none {
            region = proven::bits.len;
            proven::beginUnit(m.unit, m.nodes.len as u32);
        }
        regions.push(region);
    }
    planReads(units, plan, prior);
    restoreProofs(plan, prior);
    var nodes: i64 = 0;
    for m, i in units {
        if proofs[i] != UnitProof.none && !reused[i] { nodes += m.nodes.len; }
    }
    if nodes == 0 { return candidates, 1; }

    var needs: Requirement[>..<] = [];
    var heads = dictionary<BindingRef, i64>{};
    var visited: bool[>..<] = [];
    var changes: Fact[>..<] = [];
    var observed: u32[>..<] = [];
    var speculative_reqs: i64[>..<] = [];
    var speculative_sites: SpeculativeSite[>..<] = [];
    var dep_edges: ReqEdge[>..<] = [];
    var pass = ProofPass {changes: changes, observed: observed, speculative_reqs: speculative_reqs,
        speculative_sites: speculative_sites, dep_edges: dep_edges, opportunistic: true,
        caller_facts: false, units: units, needs: needs, heads: heads, visited: visited, ..};
    let width = min(workers, max_proof_workers);
    let parallel = width > 1 && nodes >= parallel_proof_nodes && units.len <= max_proof_units &&
        proveOnWorkers(units, plan, pass, width);
    if !parallel {
        for i in 0..units.len {
            if proofs[i] != UnitProof.none && !reused[i] { proveUnit(units, plan, i, pass); }
        }
    }
    for i in 0..proven::unit_offsets.len { proven::unit_offsets[i] = regions[i]; }
    return candidates, if parallel { width as u32 } else { 1 };
}
