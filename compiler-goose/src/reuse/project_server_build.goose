// Encode and bound the complete response before the revision commits.
namespace squid_reuse_project_server;
namespace reloc = squid_direct_relocations;
namespace err = squid_error;
import .project_server;
import config_state;
import direct.writer;
import driver.index_proofs;
import support.native;
namespace image = squid_reuse_body_image;
struct AssetRange {id:u32,path:const u8[:],mediaType:const u8[:],sha256:const u8[:],start:u32,length:u32}
struct AssetDependency {path:const u8[:],sha256:Text}
struct DefinitionRead {filename:const u8[:],start:u32,end:u32}
struct SourceLoad {sourceReads:i64=0,reusedSyntaxModules:i64=0}
struct AnalysisStats {
    path:const u8[:]="fresh",
    lambdaSetsReused:bool=false,
    storageHits:u32=0,
    proofSites:i64=0,
    proofsRestored:bool=false,
    proofUnitsReused:u32=0,
    inputs:const u8[:]="none",
    storageInvalidated:i64=0,
    storageWalks:i64=0,
    storageEntries:i64=0,
    replayedInstances:i64=0,
    validationUs:u64=0,
    summaryBytes:i64=0,
}
struct BuildStats {analysis:AnalysisStats=AnalysisStats{},artifactHit:bool=false,sourceLoad:SourceLoad=SourceLoad{},relocatedOperands:i64=-1,reusedStagedWasm:bool=false,stagedDefinitions:const DefinitionRead[:]=default<const DefinitionRead[:]>(),frontend:squid_reuse_dependency_consumer::Stats,sourceBytes:i64,freshModules:i64,cachedModules:i64,emittedFunctions:i64,sparksVectorized:i64=0,sparksScalarFallback:i64=0,phaseProfile:squid_phase_profile::Record}
struct BuildReply {id:u32,revision:u64,stats:BuildStats,wasm_bytes:i64,ranges:const AssetRange[:]=default<const AssetRange[:]>(),dependencies:const AssetDependency[:]=default<const AssetDependency[:]>(),assets:squid_backend_native_assets::Candidate?=null}
fn jsonStringify(self_:BuildReply,writer:Writer&)->Error {writer.beginObject();writer.field("kind","build");writer.field("id",self_.id);writer.field("epoch",epoch);writer.field("revision",self_.revision);writer.field("success",true);writer.key("stats");writer.beginObject();
    if self_.stats.artifactHit {writer.field("artifactHit",true);}
    if !self_.stats.artifactHit {writer.field("analysis",self_.stats.analysis);}
    writer.field("frontend",self_.stats.frontend);writer.field("sourceBytes",self_.stats.sourceBytes);
    writer.field("freshModules",self_.stats.freshModules);writer.field("cachedModules",self_.stats.cachedModules);
    writer.field("sourceLoad",self_.stats.sourceLoad);
    if self_.stats.relocatedOperands>=0 {writer.field("relocatedOperands",self_.stats.relocatedOperands);}
    writer.field("emittedFunctions",self_.stats.emittedFunctions);
    if self_.stats.sparksVectorized!=0 || self_.stats.sparksScalarFallback!=0 {
        writer.field("sparksVectorized",self_.stats.sparksVectorized);
        writer.field("sparksScalarFallback",self_.stats.sparksScalarFallback);
    }
    writer.field("phaseProfile",self_.stats.phaseProfile);
    let inputs .= self_.assets;
    if inputs && inputs.tracks_inputs {writer.field("reusedStagedWasm",self_.stats.reusedStagedWasm);writer.field("stagedDefinitions",self_.stats.stagedDefinitions);}
    writer.endObject();let assets .= self_.assets;if assets {writer.field("wasmBytes",self_.wasm_bytes);writer.field("assets",self_.ranges);writer.field("assetDependencies",self_.dependencies);writer.field("assetStats",assets.stats);}writer.endObject();return writer.failure;}
// Profiled sessions clock this build until its stats are published.
fn build(writer:squid_io::Writer,opened:OpenProject&,replay:squid_reuse_body_image::Replay&,id:u32,sources:const Source[:],asset_sources:const Source[:])->Error {
    var trace=squid_phase_profile::Trace{..};if opened.profile_trace {trace=squid_phase_profile::initTrace(id);}var trace_ref:squid_phase_profile::Trace?=null;if trace.key.slot!=0 {trace_ref .= trace;}let trace_installation=squid_phase_profile::installTrace(trace_ref);
    var profile=squid_phase_profile::Profile{..};if opened.profile_backend {profile=squid_phase_profile::initProfile();}var installation=squid_support::none<squid_phase_profile::Installation>();if profile.key.slot!=0 {installation=squid_support::some(squid_phase_profile::install(profile));}
    let error=buildAssets(writer,opened,replay,id,sources,asset_sources,profile);
    if installation.present {installation.value.restore();}profile.deinit();trace_installation.restore();trace.deinit();return error;
}
fn buildAssets(writer:squid_io::Writer,opened:OpenProject&,replay:squid_reuse_body_image::Replay&,id:u32,sources:const Source[:],asset_sources:const Source[:],profile:squid_phase_profile::Profile&)->Error {
    var assets:squid_backend_native_assets::Candidate?=null;
    if opened.assets.present {
        let timing=squid_phase_profile::enter(squid_phase_profile::Phase.assets);let candidate,error=opened.assets.value.prepare(opened.entry,sources,asset_sources);timing.exit();if error!=Error.none {return operationFailure(writer,opened,id,err::error_name(error),"Unable to prepare native asset inputs");}assert(candidate);assets .= candidate;
        if assets.issue.present {let found=assets.issue.value;let error=reject(writer,id,opened.revisions,Diagnostic{filename:found.filename,stage:"asset",code:found.code,start:found.start,end:found.end,message:found.message,..});assets.deinit();return error;}
    }
    let committed,error=buildSources(writer,opened,replay,id,sources,assets,profile,asset_sources.len==0);if assets {if !committed {assets.deinit();}}return error;
}
// All successful builds commit a revision. The asset session takes its
// candidate at that same point.
fn buildSources(writer:squid_io::Writer,opened:OpenProject&,replay:squid_reuse_body_image::Replay&,id:u32,sources:const Source[:],assets:squid_backend_native_assets::Candidate?,profile:squid_phase_profile::Profile&,disk_assets:bool)->bool,Error {
    var merged:Source[>..]=[];let complete_sources=composeSources(sources,assets,merged);
    var artifact=Artifact{};
    // Ordinary builds cache disk inputs only. Lint opts in on open and
    // sends the exact overlay set for each trial, including the baseline.
    let applicable=if opened.lint_cache {sources.len!=0} else {sources.len==0};
    if disk_assets && applicable && artifactEligible(opened,assets) {
        artifact=artifactKey(opened,complete_sources,sources.len);
    }
    // A hit returns a complete module without installing a partial Core
    // image. After a miss let ordinary retained compilation own the session.
    if artifact.enabled && !opened.lint_refresh && opened.core.units.len==0 {
        var wasm:u8[>..]=[];
        var stats=BuildStats{..};
        let timing=squid_phase_profile::enter(squid_phase_profile::Phase.load);
        let hit=loadArtifact(artifact,opened.lint_prefix,opened.options_owner.options(),complete_sources,stats,wasm);
        timing.exit();
        if hit {
            if profile.key.slot!=0 {stats.phaseProfile=profile.record();}
            return sendBuild(writer,opened,id,assets,stats,wasm[..],null);
        }
    }
    // A cached prefix has no retained Core state. Never compile just a
    // suffix against an empty session. Have the client restart from its
    // original baseline in write-only mode, preserving trial order.
    if opened.lint_cache && !opened.lint_refresh && opened.revisions!=0 && opened.core.units.len==0 {
        return false,operationFailure(writer,opened,id,"lint_cache_miss","Rebuild lint trials from the original baseline");
    }
    var snapshot,error=squid_reuse_revision_inputs::initWithSources(opened.options_owner.options(),complete_sources);if error!=Error.none {if error==Error.out_of_memory {return false,error;}return false,operationFailure(writer,opened,id,err::error_name(error),"Compiler operation failed");}
    let committed,failure=buildSnapshot(writer,opened,replay,id,assets,profile,snapshot,artifact);snapshot.deinit();return committed,failure;
}
fn buildSnapshot(writer:squid_io::Writer,opened:OpenProject&,replay:squid_reuse_body_image::Replay&,id:u32,assets:squid_backend_native_assets::Candidate?,profile:squid_phase_profile::Profile&,snapshot:squid_reuse_revision_inputs::Snapshot&,artifact:Artifact)->bool,Error {
    var allow_reuse=true;
    loop {
        var candidate=Retained{..};var reused=false;var load=SourceLoad{};
        var preparation,error=opened.prepare(snapshot,candidate,allow_reuse,reused,load.reusedSyntaxModules);
        load.sourceReads=snapshot.counts().source_reads;
        if error!=Error.none {candidate.deinit();if error==Error.out_of_memory {return false,error;}return false,operationFailure(writer,opened,id,err::error_name(error),"Compiler operation failed");}
        var retry=false;
        let committed,failure=buildPrepared(writer,opened,replay,id,assets,profile,preparation,reused,candidate.source.lease!=0,load,retry,snapshot,artifact);
        if committed && candidate.source.lease!=0 {
            if reused {candidate.completeFrom(opened.checked);}
            match preparation {ready payload=>{
                opened.core.deinit();opened.checked.deinit();
                opened.checked=candidate;candidate=Retained{..};
                opened.core=payload.value;preparation=squid_reuse_partial_dependency::Preparation.inactive;
            },_=>{abort("committed revision requires prepared Core");}}
        }
        // Re-root replay's Core slice onto the retained catalog even on a
        // zero-edit commit (candidate.source.lease == 0) before preparation.deinit().
        if committed && replay.valid && opened.core.catalog_owner.lease!=0 {
            replay.types.units=opened.core.catalog_owner.mutable(opened.core.units);
        }
        preparation.deinit();candidate.deinit();
        if !retry {return committed,failure;}
        allow_reuse=false;
    }
}
// Core paths have already been resolved. Compare them with the same spelling
// of the library and prelude, including drive separators and symlink targets.
fn indexProofSkips(opened: const OpenProject&, paths: const u8[:][:], skip: bool[>..<]&) {
    let opts = opened.options_owner.options();
    var root: u8[>..<] = [];
    var prelude: u8[>..<] = [];
    if opts.std_root.present {
        let _ = squid_reuse_source_overlays::canonicalPath(opts.std_root.value, root);
    }
    if opts.prelude_path.present {
        let _ = squid_reuse_source_overlays::canonicalPath(opts.prelude_path.value, prelude);
    }
    for path in paths {
        skip.push(squid_reuse_project::isStdPath(path, opts, root[..]) || (prelude.len != 0 && path == prelude[..]));
    }
}
fn proofSource(snapshot: const squid_reuse_revision_inputs::Snapshot&, path: const u8[:]) -> const u8[:] {
    if squid_index_proofs::explain_proofs {
        let captured = snapshot.capturedSource(path);
        if captured.present { return captured.value; }
    }
    return "";
}
fn buildPrepared(writer:squid_io::Writer,opened:OpenProject&,replay:squid_reuse_body_image::Replay&,id:u32,assets:squid_backend_native_assets::Candidate?,profile:squid_phase_profile::Profile&,preparation:Preparation&,reused:bool,retainable:bool,load:SourceLoad,retry:bool&,snapshot:const squid_reuse_revision_inputs::Snapshot&,artifact:Artifact)->bool,Error {
    match preparation {
        inactive=>{return false,Error.missing_rejection_diagnostic;},
        rejected payload=>{let diagnostic,error=issue(payload.value,opened.entry);if error!=Error.none {return false,error;}return false,reject(writer,id,opened.revisions,diagnostic);},
        ready payload=>{
            let timing=squid_phase_profile::enter(squid_phase_profile::Phase.backend);
            // 0-changed-module fast path: every Core unit is borrowed unchanged
            // from the already-validated previous revision, so wire schemas,
            // purity, and NonStagedReceipt are identical without re-running.
            var inputs:i64=-1;
            let all_cached = reused && payload.value.cachedCount()==payload.value.units.len;
            let track=(retainable || reused) && !squid_direct_writer::testModeEnabled();
            let validation_start=if opened.profile_backend {squid_native::clock_ns()} else {0};
            let version_ok=opened.image.receipt.valid && opened.image.receipt.analysis_version==image::analysis_version;
            let old_sites=opened.image.receipt.proof_sites;
            var matched=image::Match.incompatible;
            var proofs_reused:u32=0;
            if track && reused && version_ok {matched=image::matchInputs(opened.core,payload.value);}
            let stable=matched!=image::Match.incompatible;
            let runtime=squid_config_state::runtime_index_checks;
            var restored=matched==image::Match.identical && runtime;
            var have_proofs = false;
            var proof_kinds:u32[>..<]=[];
            var skip: bool[>..<] = [];
            if !restored {
                indexProofSkips(opened, payload.value.paths, skip);
                if !runtime && (matched==image::Match.literals || matched==image::Match.identical) {
                    restored=image::canRestoreStrict(opened.image.receipt.proof_kinds,opened.core,payload.value,skip[..]);
                }
            }
            if restored {
                image::restoreProofSites(payload.value.units,old_sites);
                proof_kinds.append(opened.image.receipt.proof_kinds);
            } else if runtime {
                var same: bool[>..] = [];
                if version_ok { image::unchangedUnits(opened.checked.source, opened.core, payload.value, same); }
                let prior = squid_index_proofs::PriorProofs {same: same[..], kinds: opened.image.receipt.proof_kinds, sites: old_sites};
                have_proofs = squid_index_proofs::opportunistic(payload.value.units, skip[..], emitWorkerCount(opened,payload.value.units.len,payload.value.source_bytes) as i64, prior);
                proof_kinds.append(squid_index_proofs::unit_kinds[..]);
                proofs_reused = squid_index_proofs::reused_units;
            } else {
                let failure, ierr = squid_index_proofs::check(payload.value.units, skip[..], track);
                if track {
                    have_proofs=true;
                    proof_kinds.append(squid_index_proofs::strict_inputs[..]);
                }
                if ierr != Error.none {
                    timing.exit();
                    return false, operationFailure(writer, opened, id, err::error_name(ierr), "Compiler operation failed");
                }
                if failure.node != 0 {
                    timing.exit();
                    let path = payload.value.paths[failure.unit-1];
                    let source = payload.value.units[failure.unit-1].span(failure.node);
                    let code = if failure.impossible { "array_bounds" } else { "index_proof_required" };
                    var message: u8[>..] = [];
                    squid_index_proofs::describeFailure(payload.value.units, failure, if failure.source_unit != 0 { payload.value.paths[failure.source_unit-1] } else { "" }, message, proofSource(snapshot, path));
                    return false, reject(writer, id, opened.revisions, Diagnostic{filename: path, stage: "check-project", code: code, start: source.start, end: source.end, message: message[..], ..});
                }
            }
            if assets {
                inputs=assets.allocation_index;
                let previous .= opened.assets.value.last;
                let external_wasm = track && opened.image.bytes.len!=0;
                if previous && all_cached && (runtime || restored) && (!track || version_ok) && previous.cached_receipt_valid && assets.reuseStagedWasm(previous,external_wasm) {
                    timing.exit();
                    let cached_receipt = previous.cached_receipt;
                    let cached_bytes = if previous.cached_wasm.len!=0 { previous.cached_wasm } else { opened.image.bytes };
                    let result=Emission{result:squid_reuse_dependency_consumer::Result{compiled:squid_reuse_dependency_consumer::Compiled{bytes:squid_reuse_dependency_consumer::ownBytes(cached_bytes),emitted_functions:previous.cached_functions,..},stats:payload.value.stats,..},source_bytes:payload.value.source_bytes,cached_modules:payload.value.units.len,..};
                    let committed,error=buildEmitted(writer,opened,id,assets,profile,result,payload.value,load,cached_receipt,-1,!track);var owned=result;owned.deinit();return committed,error;
                }
            }
            // Relocation cannot update the test export list or its custom section.
            // Projects declaring compile-time inputs may reuse/replay only when
            // every previously read input file and staged definition unit is unchanged.
            var current_non_staged=squid_check_wire_schema::NonStagedReceipt{};
            var pinfo=squid_check_wire_schema::ProgramInfo{};
            var has_analysis=false;
            let skip_unchanged = track && all_cached && (runtime || restored) && opened.image.receipt.valid && opened.image.bytes.len!=0 && (opened.image.receipt.non_staged.kernel_staging_sites_count==0 || opened.image.receipt.staged_dep_units_valid);
            let skip_wire_schema = version_ok && (skip_unchanged || (track && reused && opened.image.bytes.len!=0 && squid_reuse_body_image::canSkipWireSchema(opened.image.receipt,opened.core,payload.value)));
            if skip_wire_schema {
                current_non_staged=opened.image.receipt.non_staged;
            } else {
                // Validate wire schemas and full non-staged LayoutReceipt
                // once before any retained/cached fast path (§4.1 item 3), and pass `pinfo`
                // straight into emission so the pass never runs twice.
                let r_ws = squid_phase_profile::region("direct.wire_schema", payload.value.entry, 0, 0);
                squid_check_wire_schema::analyzeWithForkFlags(payload.value.units,payload.value.entry,payload.value.unit_has_fork,pinfo);
                if pinfo.issue.failed {
                    r_ws.exit();
                    timing.exit();
                    if reused { if replay.used { replay.valid=false; replay.needs_reset=true; } retry=true; return false,Error.none; }
                    var code:const u8[:]=default<const u8[:]>();
                    match pinfo.issue.code { const for <N,V> in variants<squid_check_diagnostic_code::Code> { V=>{code=N;}, } }
                    if pinfo.issue.unit!=0 && pinfo.issue.unit<=payload.value.paths.len {
                        return false,reject(writer,id,opened.revisions,Diagnostic{filename:payload.value.paths[pinfo.issue.unit-1],stage:"emit",code:code,start:pinfo.issue.span.start,end:pinfo.issue.span.end,message:pinfo.issue.message,..});
                    }
                    return false,reject(writer,id,opened.revisions,Diagnostic{filename:opened.entry,stage:"emit",code:code,start:pinfo.issue.span.start,end:pinfo.issue.span.end,message:pinfo.issue.message,..});
                }
                current_non_staged=squid_check_wire_schema::computeNonStagedReceipt(payload.value.units,payload.value.entry,pinfo);
                r_ws.exit();
                has_analysis=true;
            }
            var bytes=default<u8[:]>();
            var operands:i64=-1;
            var replayed=false;
            var pending=reloc::Snapshot{};
            var staged_inputs_ok=true;
            var previous_assets:const squid_backend_native_assets::Candidate?=null;
            if assets && assets.tracks_inputs {
                previous_assets .= opened.assets.value.last;
                staged_inputs_ok = previous_assets!=null && assets.probeStagedInputs(previous_assets,payload.value.borrowed);
            }
            var sites:u32[>..<]=[];
            if restored {sites.append(old_sites);}
            else if have_proofs {image::collectProofSites(sites);}
            let proof_words=sites.len+proof_kinds.len;
            let prior_storage=if replay.valid {replay.state.storage_count} else {0};
            let proof_safe=version_ok && ((sites.len==0 && old_sites.len==0) || (stable && sites[..]==old_sites));
            let validation_us=if opened.profile_backend {(squid_native::clock_ns()-validation_start)/1000} else {0};
            let eligible=proof_safe && track && reused && staged_inputs_ok;
            let can_reuse_image=eligible && image::canReuseReceipt(opened.image.receipt,current_non_staged,payload.value);
            let process_edit=eligible && !can_reuse_image && has_analysis && matched==image::Match.literals &&
                image::canRelocateProcess(opened.image.receipt,current_non_staged,pinfo.dep_units[..]);
            var edits:u32[>..<]=[];
            if can_reuse_image || process_edit {
                if stable && matched!=image::Match.operators {operands=image::relocate(opened.image,opened.core,payload.value,replay,edits,process_edit);}
                if can_reuse_image && operands<0 && replay.valid {
                    replayed=squid_reuse_body_image::replayEdits(matched,opened.image,opened.core,payload.value,replay,bytes,pending);
                }
                if (operands>=0 || replayed) && assets && assets.tracks_inputs {
                    assert(previous_assets!=null);
                    if !assets.commitStagedInputs(previous_assets) {
                        if operands>=0 {
                            squid_reuse_body_image::applyOperands(opened.image,opened.core,replay,edits[..]);
                        } else {squid_reuse_dependency_consumer::freeBytes(bytes);}
                        bytes=default<u8[:]>();
                        operands=-1;
                        replayed=false;
                        pending.deinit();
                    }
                }
            }
            var result=Emission{};
            if operands>=0 || replayed {
                let compiled=squid_reuse_dependency_consumer::Compiled{bytes:if operands>=0 {opened.image.bytes} else {bytes},emitted_functions:opened.image.functions,sparks_vectorized:opened.image.sparks_vectorized,sparks_scalar_fallback:opened.image.sparks_scalar_fallback,..};
                let cached=payload.value.cachedCount();
                result=Emission{result:squid_reuse_dependency_consumer::Result{compiled:compiled,stats:payload.value.stats,..},source_bytes:payload.value.source_bytes,fresh_modules:payload.value.units.len-cached,cached_modules:cached,..};
            } else {
                if !has_analysis {
                    squid_check_wire_schema::analyzeWithForkFlags(payload.value.units,payload.value.entry,payload.value.unit_has_fork,pinfo);
                }
                if track { reloc::begin(); }
                let emit_w=emitWorkerCount(opened,payload.value.units.len,payload.value.source_bytes);
                squid_direct_writer::setEmitWorkers(emit_w);
                var emitted=Emission{};
                var error=Error.none;
                if track && !replay.used {
                    emitted,error=squid_reuse_body_image::emitTrackedWithAnalysis(payload.value,replay,pinfo,inputs);
                } else {
                    if replay.used { replay.valid=false; replay.needs_reset=true; }
                    emitted,error=payload.value.emitWithAnalysis(pinfo,inputs);
                }
                squid_direct_writer::setEmitWorkers(1);
                if track { pending=reloc::finish(); }
                if error!=Error.none { if replay.used { replay.valid=false; replay.needs_reset=true; } pending.deinit();timing.exit();return false,error; }
                result=emitted;
            }
            timing.exit();
            if reused && result.result.compiled.failed { if replay.used { replay.valid=false; replay.needs_reset=true; } pending.deinit();result.deinit();retry=true;return false,Error.none; }
            let retained_state=track && replay.valid;
            var kind:const u8[:]="none";
            if track && reused {
                if !version_ok {kind="version";}
                else if !stable {kind="incompatible";}
                else if !proof_safe {kind="proof-change";}
                else if matched==image::Match.identical {kind="identical";}
                else if matched==image::Match.operators {kind="operators";}
                else {kind="literals";}
            }
            let analysis=AnalysisStats{
                path:if operands>=0 {"relocate"} else if replayed {"replay"} else {"fresh"},
                lambdaSetsReused:(replayed || operands>=0) && replay.valid && replay.state.ls_ready,
                storageHits:if replayed {replay.state.storage_hits} else {0},
                proofSites:sites.len/2,
                inputs:kind,
                proofsRestored:restored,
                proofUnitsReused:proofs_reused,
                storageInvalidated:if replayed {replay.state.storage_invalidated} else if operands<0 {prior_storage} else {0},
                storageWalks:if retained_state && operands<0 {replay.state.storage_walks} else {0},
                storageEntries:if retained_state {replay.state.storage_count} else {0},
                replayedInstances:if replayed {replay.state.replayed_instances} else {0},
                validationUs:validation_us,
                summaryBytes:if retained_state {image::summaryBytes(replay.state,proof_words)} else {proof_words*4},
            };
            var record: const squid_reuse_revision_inputs::Snapshot? = null;
            if artifact.enabled { record .= snapshot; }
            let committed,error=buildEmitted(writer,opened,id,assets,profile,result,payload.value,load,current_non_staged,operands,!track,record,analysis,artifact);
            if operands>=0 {
                // Relocations borrow the image. Never transfer or free it.
                result.result.compiled.bytes=default<u8[:]>();
                if !committed {squid_reuse_body_image::applyOperands(opened.image,opened.core,replay,edits[..]);}
            }
            if committed {
                // Commit the process digest with the patched bytes, never on a rejected edit.
                if process_edit && operands>=0 {opened.image.receipt.non_staged=current_non_staged;}
                if operands<0 {
                    var preserved_receipt=squid_reuse_body_image::LayoutReceipt{};
                    if replayed {
                        preserved_receipt=opened.image.receipt;
                        opened.image.receipt=squid_reuse_body_image::LayoutReceipt{};
                    }
                    opened.image.deinit();
                    opened.image.layout=pending;
                    pending=reloc::Snapshot{};
                    if replayed {
                        opened.image.receipt=preserved_receipt;
                    }
                }
                if track && operands<0 {
                    squid_reuse_dependency_consumer::freeBytes(opened.image.bytes);
                    opened.image.bytes=result.result.compiled.bytes;
                    result.result.compiled.bytes=default<u8[:]>();
                    opened.image.functions=result.result.compiled.emitted_functions;
                    opened.image.sparks_vectorized=result.result.compiled.sparks_vectorized;
                    opened.image.sparks_scalar_fallback=result.result.compiled.sparks_scalar_fallback;
                    if operands<0 && !replayed {
                        squid_reuse_body_image::deinitLayoutReceipt(opened.image.receipt);
                        opened.image.receipt=squid_reuse_body_image::LayoutReceipt{
                            analysis_version:squid_reuse_body_image::analysis_version,
                            proof_sites:squid_reuse_dependency_consumer::ownU32s(sites[..]),
                            proof_kinds:squid_reuse_dependency_consumer::ownU32s(proof_kinds[..]),
                            valid:true,
                            non_staged:current_non_staged,
                            staged_dep_units_valid:result.result.compiled.staged_dep_units_valid,
                            staged_dep_units:result.result.compiled.staged_dep_units,
                            staged_value_digest:result.result.compiled.staged_value_digest,
                            kernel_dep_units:squid_reuse_dependency_consumer::ownU32s(pinfo.dep_units[..]),
                        };
                        result.result.compiled.staged_dep_units=default<u32[:]>();
                    }
                }
                // A recheck can change the set of observed literals without
                // changing any proven site. Publish it only with the new image.
                if track && !runtime && !restored && (operands>=0 || replayed) {
                    squid_reuse_dependency_consumer::freeU32s(opened.image.receipt.proof_kinds);
                    opened.image.receipt.proof_kinds=squid_reuse_dependency_consumer::ownU32s(proof_kinds[..]);
                }
                if !replay.valid && replay.used { replay.needs_reset=true; }
            } else {
                if (operands<0 || !replay.valid) && replay.used { replay.valid=false; replay.needs_reset=true; }
            }
            pending.deinit();result.deinit();return committed,error;
        }
    }
}
fn buildEmitted(writer:squid_io::Writer,opened:OpenProject&,id:u32,assets:squid_backend_native_assets::Candidate?,profile:squid_phase_profile::Profile&,result:const Emission&,prepared:const squid_reuse_partial_dependency::Prepared&,load:SourceLoad,receipt:squid_check_wire_schema::NonStagedReceipt,operands:i64=-1,store_staged_wasm:bool=true,snapshot:const squid_reuse_revision_inputs::Snapshot?=null,analysis:AnalysisStats=AnalysisStats{},artifact:Artifact=Artifact{})->bool,Error {
    if result.result.compiled.failed {let diagnostic,error=issue(result,opened.entry);if error!=Error.none {return false,error;}return false,reject(writer,id,opened.revisions,diagnostic);}
    let wasm:const u8[:]=result.result.compiled.bytes;var phases=squid_phase_profile::Record{..};if profile.key.slot!=0 {phases=profile.record();}
    var reads:DefinitionRead[>..]=[];var reused_wasm=false;
    if assets {
        reused_wasm=assets.reused_wasm;
        for use in assets.read_definitions.items {
            let span=prepared.units[use.unit-1].binding(use.binding).span;
            reads.push(DefinitionRead{prepared.paths[use.unit-1],span.start,span.end});
        }
        let saved=assets.keepStagedWasm(wasm,result.result.compiled.emitted_functions,receipt,store_staged_wasm);if saved!=Error.none {return false,saved;}
    }
    let stats=BuildStats{analysis:analysis,sourceLoad:load,relocatedOperands:operands,reusedStagedWasm:reused_wasm,stagedDefinitions:reads[..],frontend:result.result.stats,sourceBytes:result.source_bytes,freshModules:result.fresh_modules,cachedModules:result.cached_modules,emittedFunctions:result.result.compiled.emitted_functions,sparksVectorized:result.result.compiled.sparks_vectorized,sparksScalarFallback:result.result.compiled.sparks_scalar_fallback,phaseProfile:phases};
    return sendBuild(writer,opened,id,assets,stats,wasm,snapshot,artifact);
}
fn sendBuild(writer:squid_io::Writer,opened:OpenProject&,id:u32,assets:squid_backend_native_assets::Candidate?,stats:BuildStats,wasm:const u8[:],snapshot:const squid_reuse_revision_inputs::Snapshot?,artifact:Artifact=Artifact{})->bool,Error {
    var ranges:AssetRange[>..]=[];var dependencies:AssetDependency[>..]=[];var payload_size=wasm.len;
    if assets {
        if payload_size>squid_reuse_project_frames::max_frame_bytes-8 {return false,operationFailure(writer,opened,id,"response_limit","Build reply exceeds protocol limits");}
        for resource in assets.resources.items {if resource.bytes.len>squid_reuse_project_frames::max_frame_bytes-8-payload_size {return false,operationFailure(writer,opened,id,"response_limit","Build reply exceeds protocol limits");}payload_size+=resource.bytes.len;}
        var start=wasm.len;for index in 0..assets.resources.items.len {let resource .= assets.resources.items[index];ranges.push(AssetRange{id:resource.id,path:resource.path,mediaType:resource.mediaType,sha256:assets.resources.items[index].sha256[..],start:start as u32,length:resource.bytes.len as u32});start+=resource.bytes.len;}
        for index in 0..assets.dependencies.items.len {let dependency .= assets.dependencies.items[index];var digest=squid_support::none<const u8[:]>();if dependency.sha256.present {digest=squid_support::some<const u8[:]>(assets.dependencies.items[index].sha256.value[..]);}dependencies.push(AssetDependency{dependency.path,digest});}
    }
    var metadata:u8[>..]=[];let encoded=encodeMetadata(BuildReply{id:id,revision:opened.revisions+1,stats:stats,wasm_bytes:wasm.len,ranges:ranges[..],dependencies:dependencies[..],assets:assets,..},metadata);if encoded!=Error.none {return false,operationFailure(writer,opened,id,err::error_name(encoded),"Unable to encode build reply");}
    let bounded=squid_reuse_project_frames::checkLengths(metadata.len,payload_size);if bounded!=Error.none {return false,operationFailure(writer,opened,id,"response_limit","Build reply exceeds protocol limits");}
    var parts:const u8[:][>..<]=[];if assets {parts.push(wasm);for index in 0..assets.resources.items.len {parts.push(assets.resources.items[index].bytes);}}
    if snapshot && (stats.cachedModules==0 || artifact.lint) {
        saveArtifact(artifact,opened.lint_prefix,snapshot,stats,wasm);
    }
    // Metadata and all segment lengths are encoded and bounded before the
    // revision commits. The asset commit keeps the borrowed asset bytes
    // through the final write.
    opened.revisions+=1;if assets {opened.assets.value.commit(assets);}
    if parts.len!=0 {return true,squid_reuse_project_frames::writeParts(writer,metadata[..],parts[..]);}return true,squid_reuse_project_frames::write(writer,metadata[..],wasm);
}
