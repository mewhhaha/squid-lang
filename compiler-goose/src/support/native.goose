namespace squid_native;

// Scalar representation and operating-system services only. Compiler stages
// and guest code generation remain Goose code.
extern fn fresh_owner_id() -> u64 = "squid_owner_id";
extern fn f32_bits(value: f32) -> u32 = "squid_f32_bits";
extern fn f32_from_bits(value: u32) -> f32 = "squid_f32_from_bits";
extern fn f64_bits(value: f64) -> u64 = "squid_f64_bits";
extern fn f64_from_bits(value: u64) -> f64 = "squid_f64_from_bits";
extern fn copy_u32(dst: u32&, src: const u8&, count: u64) = "squid_copy_u32";
extern fn copy_u8(dst: u8&, src: const u8&, count: u64) = "squid_copy_u8";
extern fn equal_bytes(left: const u8&, right: const u8&, count: u64) -> bool = "squid_equal_bytes";
fn sameBytes(left: const u8[:], right: const u8[:]) -> bool {
    return left.len == right.len && (left.len == 0 || equal_bytes(left[0], right[0], left.len as u64));
}
extern fn copy_flat(dst: const u8&, src: const u8&, count: u64) = "squid_copy_flat";
extern fn read(fd: i32, first: u8&, count: u64) -> i64 = "squid_read";
extern fn write(fd: i32, first: const u8&, count: u64) -> i64 = "squid_write";
extern fn open_read(path: const u8&) -> i32 = "squid_open_read";
extern fn open_regular(path: const u8&, maximum:u64) -> i32 = "squid_open_regular";
extern fn open_regular_sized(path: const u8&, maximum:u64, size_out:i64&) -> i32 = "squid_open_regular_sized";
extern fn open_regular_nofollow_sized(path: const u8&, maximum:u64, size_out:i64&) -> i32 = "squid_open_regular_nofollow_sized";
extern fn open_write(path: const u8&, exclusive: bool) -> i32 = "squid_open_write";
extern fn close(fd: i32) -> i32 = "squid_close";
extern fn sync(fd: i32) -> i32 = "squid_sync";
extern fn file_size(fd: i32) -> i64 = "squid_file_size";
extern fn rename_file(before: const u8&, after: const u8&) -> i32 = "squid_rename";
extern fn remove_file(path: const u8&) -> i32 = "squid_remove";
extern fn clock_ns() -> u64 = "squid_clock_ns";
extern fn thread_cpu_ns() -> u64 = "squid_thread_cpu_ns";
extern fn peak_rss_kib() -> u64 = "squid_peak_rss_kib";
extern fn thread_id() -> u64 = "squid_thread_id";
extern fn random_u64() -> u64 = "squid_random_u64";
extern fn process_id() -> u32 = "squid_process_id";
extern fn real_path(path: const u8&, out: u8&, capacity: u64) -> i64 = "squid_real_path";
extern fn atomic_add(value: u64&, amount: u64) -> u64 = "squid_atomic_add";
extern fn atomic_sub(value: u64&, amount: u64) -> u64 = "squid_atomic_sub";
extern fn atomic_max(value: u64&, candidate: u64) -> u64 = "squid_atomic_max";
extern fn atomic_load(value: const u64&) -> u64 = "squid_atomic_load";
extern fn platform_is_linux() -> u32 = "squid_platform_is_linux";
fn thread_cpu_available() -> bool { platform_is_linux() != 0 }
extern fn debug_write_raw(first: const u8&, count: u64) = "squid_debug_write";
fn debug_write(bytes: const u8[:]) {
    if bytes.len != 0 { debug_write_raw(bytes[0], bytes.len as u64); }
}
extern fn argument_count()->i64="squid_argument_count";
extern fn argument_size(index:i64)->i64="squid_argument_size";
extern fn argument_copy(index:i64,out:u8&,capacity:u64)->i64="squid_argument_copy";
extern fn project_cache_dir(out:u8&, capacity:u64, create:bool, lint:bool=false)->i64="squid_project_cache_dir";
extern fn environment_size(name:const u8&)->i64="squid_environment_size";
extern fn truncate(fd:i32,length:u64)->i32="squid_truncate";
extern fn available_workers()->u8="squid_available_workers";
extern fn persist_open(count:u32)->u64="squid_persist_open";
extern fn persist_set_workers(handle:u64,workers:u32)="squid_persist_set_workers";
extern fn persist_should_early(handle:u64,id:u32)->bool="squid_persist_should_early";
extern fn persist_batch_seq(handle:u64,id:u32)->u32="squid_persist_batch_seq";
extern fn persist_batch_size(handle:u64,id:u32,seq:u32)->i64="squid_persist_batch_size";
extern fn persist_read_batch(handle:u64,id:u32,seq:u32,first:u8&,length:u64)->bool="squid_persist_read_batch";
extern fn persist_wanted_binding(handle:u64,id:u32)->u32="squid_persist_wanted_binding";
extern fn persist_wait_batch(handle:u64,id:u32,seen_seq:u32,wanted_binding:u32)->i64="squid_persist_wait_batch";
extern fn persist_cached(handle:u64,unit:u32)->bool="squid_persist_cached";
extern fn persist_node(handle:u64,unit:u32,priority:u32)->bool="squid_persist_node";
extern fn persist_edge(handle:u64,consumer:u32,producer:u32)->bool="squid_persist_edge";
extern fn persist_claim(handle:u64)->i64="squid_persist_claim";
extern fn persist_publish(handle:u64,id:u32,kind:u32,first:const u8&,length:u64)->bool="squid_persist_publish";
extern fn persist_size(handle:u64,id:u32,kind:u32)->i64="squid_persist_size";
extern fn persist_wait_interface(handle:u64,id:u32)->i64="squid_persist_wait_interface";
extern fn persist_wait_core(handle:u64,id:u32)->i64="squid_persist_wait_core";
extern fn persist_wait_any_core(handle:u64,out_id:u32&)->i64="squid_persist_wait_any_core";
extern fn persist_read(handle:u64,id:u32,kind:u32,first:u8&,length:u64)->bool="squid_persist_read";
extern fn persist_read_at(handle:u64,id:u32,kind:u32,offset:u64,first:const u8&,length:u64)->bool="squid_persist_read_at";
extern fn persist_blocking(handle:u64,id:u32)->bool="squid_persist_blocking";
extern fn persist_consumers(handle:u64,id:u32)->u32="squid_persist_consumers";
extern fn persist_kill_child(pid:u32)="squid_persist_kill_child";
extern fn persist_fail(handle:u64)="squid_persist_fail";
extern fn persist_retain(handle:u64)="squid_persist_retain";
extern fn persist_close(handle:u64)="squid_persist_close";
extern fn emit_pool_open(workers:u32)->u64="squid_emit_pool_open";
extern fn emit_pool_close(handle:u64)="squid_emit_pool_close";
extern fn emit_pool_register(handle:u64,lane:u32)="squid_emit_pool_register";
extern fn emit_pool_stop(handle:u64)="squid_emit_pool_stop";
extern fn emit_pool_push_chunk(handle:u64,sync_first:const u8&,sync_len:u64,qslots_first:const u32&,pinsts_first:const u32&,job_count:u32)->bool="squid_emit_pool_push_chunk";
extern fn emit_pool_backlog(handle:u64)->u32="squid_emit_pool_backlog";
extern fn emit_pool_job_ready(handle:u64,q_slot:u32)->bool="squid_emit_pool_job_ready";
extern fn emit_pool_claim_stream(handle:u64,out_q_slot:u32&,out_p_inst:u32&,out_chunk_count:u32&)->i64="squid_emit_pool_claim_stream";
extern fn emit_pool_chunk_len(handle:u64,chunk_idx:u32)->u64="squid_emit_pool_chunk_len";
extern fn emit_pool_chunk_read(handle:u64,chunk_idx:u32,out_first:u8&,len:u64)->bool="squid_emit_pool_chunk_read";
extern fn emit_pool_publish_job(handle:u64,lane:u32,q_slot:u32,pkt_first:const u8&,len:u64)="squid_emit_pool_publish_job";
extern fn emit_pool_wait_job(handle:u64,q_slot:u32,pids_first:const u32&,pid_count:u32)->i64="squid_emit_pool_wait_job";
extern fn emit_pool_read_job(handle:u64,q_slot:u32,out_first:u8&,len:u64)->bool="squid_emit_pool_read_job";
extern fn emit_pool_worker_fail(handle:u64)="squid_emit_pool_worker_fail";
extern fn cstage_open(workers:u32,max_items:u32)->u64="squid_cstage_open";
extern fn cstage_close(handle:u64)="squid_cstage_close";
extern fn cstage_register(handle:u64,lane:u32)="squid_cstage_register";
extern fn cstage_begin_wave(handle:u64,wave_kind:u32,wave_arg:u32,item_count:u32,meta:const u8&,meta_len:u64)->bool="squid_cstage_begin_wave";
extern fn cstage_worker_wait(handle:u64,last_seq:u32,out_kind:u32&,out_arg:u32&,out_items:u32&,out_meta_len:u64&)->u32="squid_cstage_worker_wait";
extern fn cstage_read_meta(handle:u64,dst:u8&,len:u64)->bool="squid_cstage_read_meta";
extern fn cstage_put(handle:u64,lane:u32,item:u32,flags:u32,bytes:const u8&,len:u64)->bool="squid_cstage_put";
extern fn cstage_worker_done(handle:u64)="squid_cstage_worker_done";
extern fn cstage_wait_wave(handle:u64,leader_pids:const u32&,leader_count:u32)->bool="squid_cstage_wait_wave";
extern fn cstage_stop(handle:u64)="squid_cstage_stop";
extern fn cstage_fail(handle:u64)="squid_cstage_fail";
extern fn cstage_get_meta(handle:u64,item:u32,out_flags:u32&)->u32="squid_cstage_get_meta";
extern fn cstage_read(handle:u64,item:u32,dst:u8&,len:u64)->bool="squid_cstage_read";
extern fn fork_process()->i64="squid_fork";
extern fn check_reply_open()->u64="squid_check_reply_open";
extern fn check_reply_close(handle:u64)="squid_check_reply_close";
extern fn check_reply_append(handle:u64,first:const u8&,length:u64)->bool="squid_check_reply_append";
extern fn check_reply_size(handle:u64,offset:u64)->i64="squid_check_reply_size";
extern fn check_reply_copy(handle:u64,offset:u64,first:u8&,length:u64)->i64="squid_check_reply_copy";
extern fn job_exit(status:i32)="squid_job_exit";
extern fn wait_success(pid:u32)->bool="squid_wait_success";

extern fn path_kind(path:const u8&)->i32="squid_path_kind";
extern fn lstat_kind(path:const u8&)->i32="squid_lstat_kind";
extern fn directory_open(path:const u8&)->i64="squid_directory_open";
extern fn directory_next(handle:i64,out:u8&,capacity:u64)->i64="squid_directory_next";
extern fn directory_close(handle:i64)->i32="squid_directory_close";
extern fn last_errno()->i32="squid_last_errno";

// Field zero freezes the optional observer snapshot and returns its coverage.
// Other fields read that snapshot; absent native observation returns zero.
extern fn runtime_observation(field:u32)->u64="squid_runtime_observation";
extern fn runtime_memory_mark()="squid_runtime_memory_mark";

extern fn standard_prelude_file(path: const u8&, path_len: u64, maximum: u64, size_out: u32&) -> bool = "squid_standard_prelude_file";
extern fn standard_prelude_source(first:const u8&,length:u64)->bool="squid_standard_prelude_source";
extern fn worker_prelude_names()->u64="squid_worker_prelude_names";
extern fn worker_prelude_matches(first:const u8&,length:u64)->bool="squid_worker_prelude_matches";
extern fn publish_worker_prelude(handle:u64)->bool="squid_publish_worker_prelude";
extern fn worker_prelude_interface_size()->i64="squid_worker_prelude_interface_size";
extern fn worker_prelude_interface_copy(dst:u8&,length:u64)->bool="squid_worker_prelude_interface_copy";
extern fn worker_prelude_core_size()->i64="squid_worker_prelude_core_size";
extern fn worker_prelude_core_copy(dst:u8&,length:u64)->bool="squid_worker_prelude_core_copy";
extern fn standard_image(size:u64&)->u64="squid_standard_image";
extern fn standard_pack(first:const u8&,size:u64,out:u8&)->u64="squid_standard_pack";
extern fn standard_unpack(offset:u64,first:u8&,size:u64)->u64="squid_standard_unpack";
extern fn prelude_image_size() -> i64 = "squid_prelude_image_size";
extern fn map_library(fd:i32,size:u64)->u64="squid_map_library";
extern fn copy_library(handle:u64,offset:u64,dst:const u8&,count:u64)="squid_copy_library";
extern fn unmap_library(handle:u64,size:u64)="squid_unmap_library";
extern fn equal_library(handle:u64,offset:u64,first:const u8&,count:u64)->bool="squid_equal_library";
extern fn map_readonly(fd:i32,size:u64)->u64="squid_map_readonly";
extern fn equal_mapped(a:u64,off_a:u64,b:u64,off_b:u64,count:u64)->bool="squid_equal_mapped";
