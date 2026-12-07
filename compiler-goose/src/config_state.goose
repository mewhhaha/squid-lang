// Shared runtime configuration state for the Squid compiler CLI.
// Kept in a leaf module so `main -> driver.cli -> config_state` is acyclic.
namespace squid_config_state;
import direct.writer;
import inference_limits;
import source_identity;
import support.error;
import support.goosehash;
import support.bytes;
type Error=squid_error::Error;
var configured_identity:u8[32]=squid_source_identity::digest;
var runtime_index_checks=false;
fn inferenceBudget()->u64 {return squid_inference_limits::configured();}
fn refreshIdentity() {
 let limit=squid_inference_limits::configured();
 let relaxed=squid_direct_writer::relaxedSimdEnabled();
 let tails=squid_direct_writer::tailCallsEnabled();
 let mem64=squid_direct_writer::memory64Enabled();
 let single_shot=squid_direct_writer::singleShotEnabled();
 let test_mode=squid_direct_writer::testModeEnabled();
 let sb=squid_direct_writer::stackBudget();
 let hb=squid_direct_writer::heapBudget();
 let tb=squid_direct_writer::transportBudget();
 let default_budgets=sb==squid_direct_writer::default_stack_bytes && hb==squid_direct_writer::default_heap_bytes && tb==squid_direct_writer::default_transport_bytes;
 if limit==squid_source_identity::inference_budget && !relaxed && !tails && !mem64 && !single_shot && !test_mode && !runtime_index_checks && default_budgets {
  configured_identity=squid_source_identity::digest;
  return;
 }
 var hash=squid_support_goosehash::init256();
 hash.update(squid_source_identity::digest);
 if limit!=squid_source_identity::inference_budget {
  hash.update("inference-budget");
  var bytes:u8[8]=[0;8];
  squid_bytes::put_u64(bytes,0,limit);
  hash.update(bytes);
 }
 if relaxed || tails || mem64 {
  hash.update("wasm-features");
  var flags:u8[1]=[0];
  if relaxed {flags[0]|=1;}
  if tails {flags[0]|=2;}
  if mem64 {flags[0]|=4;}
  hash.update(flags);
 }
 if test_mode {hash.update("test-mode");}
 if runtime_index_checks {hash.update("runtime-index-checks");}
 if single_shot {hash.update("single-shot");}
 if !default_budgets {
  hash.update("memory-budgets");
  var bbuf:u8[12]=[0;12];
  squid_bytes::put_u32(bbuf,0,sb);
  squid_bytes::put_u32(bbuf,4,hb);
  squid_bytes::put_u32(bbuf,8,tb);
  hash.update(bbuf);
 }
 configured_identity=hash.final();
}
fn configureRuntimeIndexChecks(enabled:bool) {
 runtime_index_checks=enabled;
 refreshIdentity();
}
fn configureInferenceBudget(limit:u64)->Error {
 let error=squid_inference_limits::configure(limit);if error!=squid_error::Error.none {return error;}
 refreshIdentity();
 return squid_error::Error.none;
}
fn configureWasmFeatures(relaxed_simd:bool,tail_calls:bool) {
 squid_direct_writer::setWasmFeatures(relaxed_simd,tail_calls);
 refreshIdentity();
}
fn configureMemory64(enabled:bool) {
 squid_direct_writer::setMemory64(enabled);
 refreshIdentity();
}
fn configureTestMode(enabled:bool) {
 squid_direct_writer::setTestMode(enabled);
 refreshIdentity();
}
fn configureSingleShot(enabled:bool) {
 squid_direct_writer::setSingleShot(enabled);
 refreshIdentity();
}
fn configureReportAlloc(enabled:bool) {
 squid_direct_writer::setReportAlloc(enabled);
}
fn configureMemoryBudgets(stack_mb:u32,heap_mb:u32,transport_mb:u32) {
 squid_direct_writer::setMemoryBudgets(stack_mb*1048576,heap_mb*1048576,transport_mb*1048576);
 refreshIdentity();
}
