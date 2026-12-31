// Shared runtime configuration state for the Squid compiler CLI.
// Kept in a leaf module so `main -> driver.cli -> config_state` is acyclic.
namespace squid_config_state;
namespace wasm = squid_direct_writer;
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
 let relaxed=wasm::relaxedSimdEnabled();
 let tails=wasm::tailCallsEnabled();
 let mem64=wasm::memory64Enabled();
 let single_shot=wasm::singleShotEnabled();
 let test_mode=wasm::testModeEnabled();
 let sb=wasm::stackBudget();
 let hb=wasm::heapBudget();
 let tb=wasm::transportBudget();
 let default_budgets=sb==wasm::default_stack_bytes && hb==wasm::default_heap_bytes && tb==wasm::default_transport_bytes;
 if limit==squid_source_identity::inference_budget && !relaxed && !tails && !mem64 && !single_shot && !test_mode && !runtime_index_checks && !wasm::squidFourEnabled() && !wasm::threeEnabled() && wasm::parallelDispatchEnabled() && default_budgets {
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
 if wasm::squidFourEnabled() {hash.update("squid-four-1");}
 if wasm::threeEnabled() {hash.update("squid-three-1");}
 if wasm::threeOnly() {hash.update("only");}
 if wasm::threeBits() {hash.update("bits");}
 if test_mode {hash.update("test-mode");}
 if !wasm::parallelDispatchEnabled() {hash.update("no-parallel-dispatch");}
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
fn configureSquidFour() {
 wasm::setSquidFour();
 refreshIdentity();
}
fn configureThree(strict:bool,bits:bool) {
 wasm::setThree(strict,bits);
 refreshIdentity();
}
fn configureParallelDispatch(enabled:bool) {
 wasm::setParallelDispatch(enabled);
 refreshIdentity();
}
fn configureRuntimeIndexChecks(enabled:bool) {
 runtime_index_checks=enabled;
 refreshIdentity();
}
fn configureInferenceBudget(limit:u64)->Error {
 let error=squid_inference_limits::configure(limit);if error!=Error.none {return error;}
 refreshIdentity();
 return Error.none;
}
fn configureWasmFeatures(relaxed_simd:bool,tail_calls:bool) {
 wasm::setWasmFeatures(relaxed_simd,tail_calls);
 refreshIdentity();
}
fn configureMemory64(enabled:bool) {
 wasm::setMemory64(enabled);
 refreshIdentity();
}
fn configureTestMode(enabled:bool) {
 wasm::setTestMode(enabled);
 refreshIdentity();
}
fn configureSingleShot(enabled:bool) {
 wasm::setSingleShot(enabled);
 refreshIdentity();
}
fn configureReportAlloc(enabled:bool) {
 wasm::setReportAlloc(enabled);
}
fn configureMemoryBudgets(stack_mb:u32,heap_mb:u32,transport_mb:u32) {
 wasm::setMemoryBudgets(stack_mb*1048576,heap_mb*1048576,transport_mb*1048576);
 refreshIdentity();
}
