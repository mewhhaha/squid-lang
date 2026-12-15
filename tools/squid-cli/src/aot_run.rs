#![forbid(unsafe_code)]

use crate::Toolchain;
use crate::wasm_abi::{ArrayType, GuestValue, ParamType, ResultType, ScalarType, ValueType};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

// Embedded C runner for cached `wtime-aot --cdylib` native shared libraries.
// Keeps `squid-cli` 100% `#![forbid(unsafe_code)]` while supporting native AOT execution
// including zero-copy `squid:host_ro` memory binding (`wtime_aot_bind_ro_memory`).
const AOT_RUNNER_C: &str = r##"
#include <dlfcn.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
    void *ctx;
    uint8_t *mem;
} ActiveCall;

typedef int32_t (*fn_host_cb)(void *, ActiveCall *, uint32_t, uint64_t, uint64_t, uint64_t *);
typedef void *(*fn_new)(void *, fn_host_cb, uint64_t, uint8_t *);
typedef void (*fn_drop)(void *);
typedef uint32_t (*fn_imp_count)(void);
typedef int32_t (*fn_imp_name)(uint32_t, const uint8_t **, size_t *, const uint8_t **, size_t *);
typedef int32_t (*fn_call_export)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
typedef int32_t (*fn_call_finish)(void *, int32_t *, uint8_t *);
typedef void (*fn_mem_data)(void *, uint8_t **, size_t *);
typedef int32_t (*fn_alloc)(void *, uint32_t, uint32_t *, uint8_t *);
typedef int32_t (*fn_trap_msg)(uint8_t, const uint8_t **, size_t *);
typedef int32_t (*fn_bind_ro)(void *, uint32_t, const uint8_t *, size_t);
typedef int32_t (*fn_unbind_ro)(void *, uint32_t);
typedef int32_t (*fn_pure_worker)(const ActiveCall *, uint32_t, const uint64_t *, uint64_t *, uint8_t *);

typedef struct {
    fn_pure_worker call_worker;
    const ActiveCall *ac;
    uint32_t slot;
    uint32_t total_len;
    uint32_t chunk_count;
    uint32_t desc_ptr;
    uint32_t next_chunk;
    uint32_t failed;
} ParJob;

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cv_work;
    pthread_cond_t cv_done;
    pthread_t threads[64];
    uint32_t worker_count;
    uint64_t epoch;
    uint32_t active_done;
    int shutdown;
    ParJob *job;
} ParPool;

typedef struct {
    int32_t par_imp_idx;
    fn_pure_worker call_worker;
    uint32_t num_threads;
    int pool_init;
    ParPool pool;
} ParHostState;

static void run_par_chunks(ParJob *j) {
    for (;;) {
        uint32_t k = __atomic_fetch_add(&j->next_chunk, 1u, __ATOMIC_RELAXED);
        if (k >= j->chunk_count) break;
        if (__atomic_load_n(&j->failed, __ATOMIC_RELAXED) != 0u) break;
        uint32_t start = (uint32_t)(((uint64_t)k * (uint64_t)j->total_len) / (uint64_t)j->chunk_count);
        uint32_t end = (uint32_t)(((uint64_t)(k + 1u) * (uint64_t)j->total_len) / (uint64_t)j->chunk_count);
        uint64_t args4[4] = { (uint64_t)k, (uint64_t)start, (uint64_t)end, (uint64_t)j->desc_ptr };
        uint64_t res = 0;
        uint8_t tr = 0;
        int32_t rc = j->call_worker(j->ac, j->slot, args4, &res, &tr);
        if (rc != 0) {
            __atomic_store_n(&j->failed, 1u, __ATOMIC_RELEASE);
            break;
        }
    }
}

static void *par_pool_worker(void *arg) {
    ParPool *pool = (ParPool *)arg;
    uint64_t seen = 0;
    pthread_mutex_lock(&pool->mu);
    for (;;) {
        while (!pool->shutdown && pool->epoch == seen) {
            pthread_cond_wait(&pool->cv_work, &pool->mu);
        }
        if (pool->shutdown) {
            pthread_mutex_unlock(&pool->mu);
            return NULL;
        }
        seen = pool->epoch;
        ParJob *job = pool->job;
        pthread_mutex_unlock(&pool->mu);

        run_par_chunks(job);

        pthread_mutex_lock(&pool->mu);
        pool->active_done++;
        if (pool->active_done >= pool->worker_count) {
            pthread_cond_signal(&pool->cv_done);
        }
    }
}

static void par_pool_ensure(ParHostState *st, uint32_t bg_workers) {
    if (st->pool_init || bg_workers == 0) return;
    if (bg_workers > 63u) bg_workers = 63u;
    memset(&st->pool, 0, sizeof(st->pool));
    pthread_mutex_init(&st->pool.mu, NULL);
    pthread_cond_init(&st->pool.cv_work, NULL);
    pthread_cond_init(&st->pool.cv_done, NULL);
    st->pool.worker_count = bg_workers;
    for (uint32_t i = 0; i < bg_workers; i++) {
        if (pthread_create(&st->pool.threads[i], NULL, par_pool_worker, &st->pool) != 0) {
            st->pool.worker_count = i;
            break;
        }
    }
    st->pool_init = 1;
}

static void par_pool_destroy(ParHostState *st) {
    if (!st->pool_init) return;
    pthread_mutex_lock(&st->pool.mu);
    st->pool.shutdown = 1;
    pthread_cond_broadcast(&st->pool.cv_work);
    pthread_mutex_unlock(&st->pool.mu);
    for (uint32_t i = 0; i < st->pool.worker_count; i++) {
        pthread_join(st->pool.threads[i], NULL);
    }
    pthread_cond_destroy(&st->pool.cv_done);
    pthread_cond_destroy(&st->pool.cv_work);
    pthread_mutex_destroy(&st->pool.mu);
    st->pool_init = 0;
}

static int32_t par_host_cb(void *user_ctx, ActiveCall *ac, uint32_t imp_idx,
                           uint64_t tok, uint64_t arg_bits, uint64_t *ret_out) {
    (void)tok;
    ParHostState *st = (ParHostState *)user_ctx;
    if (!st || !ac || !ac->mem || (int32_t)imp_idx != st->par_imp_idx || !st->call_worker) {
        return 1;
    }
    uint32_t desc_ptr = (uint32_t)arg_bits;
    uint32_t slot = 0, total_len = 0, chunk_count = 0;
    memcpy(&slot, ac->mem + desc_ptr, 4);
    memcpy(&total_len, ac->mem + desc_ptr + 4, 4);
    memcpy(&chunk_count, ac->mem + desc_ptr + 8, 4);
    if (chunk_count == 0u) {
        *ret_out = 0;
        return 0;
    }
    uint32_t threads = st->num_threads;
    if (threads > chunk_count) threads = chunk_count;
    ParJob job = { st->call_worker, ac, slot, total_len, chunk_count, desc_ptr, 0u, 0u };
    if (threads <= 1u) {
        run_par_chunks(&job);
    } else {
        par_pool_ensure(st, st->num_threads > 1u ? st->num_threads - 1u : 0u);
        if (st->pool_init && st->pool.worker_count > 0u) {
            pthread_mutex_lock(&st->pool.mu);
            st->pool.job = &job;
            st->pool.active_done = 0u;
            st->pool.epoch++;
            pthread_cond_broadcast(&st->pool.cv_work);
            pthread_mutex_unlock(&st->pool.mu);

            run_par_chunks(&job);

            pthread_mutex_lock(&st->pool.mu);
            while (st->pool.active_done < st->pool.worker_count) {
                pthread_cond_wait(&st->pool.cv_done, &st->pool.mu);
            }
            pthread_mutex_unlock(&st->pool.mu);
        } else {
            run_par_chunks(&job);
        }
    }
    if (job.failed != 0u) {
        return 1;
    }
    *ret_out = 0;
    return 0;
}

static uint32_t resolve_par_threads(void) {
    const char *env = getenv("SQUID_THREADS");
    if (env && env[0] != '\0') {
        unsigned long v = strtoul(env, NULL, 10);
        if (v < 1ul) v = 1ul;
        if (v > 64ul) v = 64ul;
        return (uint32_t)v;
    }
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    if (n < 1) return 1u;
    if (n > 8) return 8u;
    return (uint32_t)n;
}

static uint64_t f64_to_bits(double v) {
    uint64_t b = 0;
    memcpy(&b, &v, 8);
    return b;
}
static double bits_to_f64(uint64_t b) {
    double v = 0;
    memcpy(&v, &b, 8);
    return v;
}
static float bits_to_f32(uint32_t b) {
    float v = 0;
    memcpy(&v, &b, 4);
    return v;
}

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static uint8_t *decode_hex(const char *hex, size_t *out_len) {
    size_t hlen = strlen(hex);
    if (hlen % 2 != 0) return NULL;
    size_t n = hlen / 2;
    uint8_t *buf = (uint8_t *)malloc(n > 0 ? n : 1);
    if (!buf) return NULL;
    for (size_t i = 0; i < n; i++) {
        int hi = hex_nibble(hex[i * 2]);
        int lo = hex_nibble(hex[i * 2 + 1]);
        if (hi < 0 || lo < 0) { free(buf); return NULL; }
        buf[i] = (uint8_t)((hi << 4) | lo);
    }
    *out_len = n;
    return buf;
}

static int32_t aot_allocate(
    void *inst,
    fn_alloc call_alloc,
    fn_call_export call_export,
    uint32_t bytes_needed,
    uint32_t *ptr_out,
    uint8_t *trap_out
) {
    if (call_alloc) {
        int32_t rc = call_alloc(inst, bytes_needed, ptr_out, trap_out);
        if (rc != 3) return rc;
    }
    uint64_t res = 0;
    int32_t rc = call_export(inst, (const uint8_t *)"squid:allocate", 14, (uint64_t)bytes_needed, &res, trap_out);
    if (rc == 0) *ptr_out = (uint32_t)res;
    return rc;
}

int main(int argc, char **argv) {
    if (argc < 6) {
        fprintf(stderr, "usage: aot_runner <lib.so> <export> <arg_kind> <res_kind> <arg_val> [extra]\n");
        return 2;
    }
    const char *lib_path = argv[1];
    const char *exp_name = argv[2];
    const char *arg_kind = argv[3];
    const char *res_kind = argv[4];
    const char *arg_val = argv[5];

    void *dl = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    if (!dl) {
        fprintf(stderr, "dlopen(%s): %s\n", lib_path, dlerror());
        return 1;
    }
    fn_new inst_new = (fn_new)dlsym(dl, "wtime_aot_new");
    fn_drop inst_drop = (fn_drop)dlsym(dl, "wtime_aot_drop");
    fn_imp_count imp_count = (fn_imp_count)dlsym(dl, "wtime_aot_import_count");
    fn_imp_name imp_name = (fn_imp_name)dlsym(dl, "wtime_aot_import_name");
    fn_call_export call_export = (fn_call_export)dlsym(dl, "wtime_aot_call_export");
    fn_call_finish call_finish = (fn_call_finish)dlsym(dl, "wtime_aot_call_finish_invocation");
    fn_mem_data mem_data = (fn_mem_data)dlsym(dl, "wtime_aot_mem_data");
    fn_alloc call_alloc = (fn_alloc)dlsym(dl, "wtime_aot_call_allocate");
    fn_trap_msg trap_msg = (fn_trap_msg)dlsym(dl, "wtime_aot_trap_message");
    fn_bind_ro bind_ro = (fn_bind_ro)dlsym(dl, "wtime_aot_bind_ro_memory");
    fn_unbind_ro unbind_ro = (fn_unbind_ro)dlsym(dl, "wtime_aot_unbind_ro_memory");
    fn_pure_worker pure_worker = (fn_pure_worker)dlsym(dl, "wtime_aot_call_pure_worker");
    if (!inst_new || !inst_drop || !call_export || !mem_data) {
        fprintf(stderr, "missing wtime_aot symbols in %s\n", lib_path);
        dlclose(dl);
        return 1;
    }

    ParHostState par_state;
    memset(&par_state, 0, sizeof(par_state));
    par_state.par_imp_idx = -1;
    par_state.call_worker = pure_worker;
    par_state.num_threads = resolve_par_threads();
    if (imp_count && imp_name) {
        uint32_t nimp = imp_count();
        for (uint32_t ii = 0; ii < nimp; ii++) {
            const uint8_t *mp = NULL, *np = NULL;
            size_t ml = 0, nl = 0;
            if (imp_name(ii, &mp, &ml, &np, &nl) == 0 &&
                ml == 9 && memcmp(mp, "squid:par", 9) == 0 &&
                nl == 8 && memcmp(np, "dispatch", 8) == 0) {
                par_state.par_imp_idx = (int32_t)ii;
                break;
            }
        }
    }

    uint8_t trap = 0;
    void *inst = inst_new(
        par_state.par_imp_idx >= 0 ? (void *)&par_state : NULL,
        par_state.par_imp_idx >= 0 ? par_host_cb : NULL,
        0,
        &trap
    );
    if (!inst) {
        fprintf(stderr, "wtime_aot_new failed (trap=%u)\n", (unsigned)trap);
        dlclose(dl);
        return 1;
    }

    uint8_t *ro_buf = NULL;
    int ro_bound = 0;
    uint64_t arg_bits = 0;
    if (strcmp(arg_kind, "unit") == 0) {
        arg_bits = 0;
    } else if (strcmp(arg_kind, "u64") == 0) {
        arg_bits = strtoull(arg_val, NULL, 10);
    } else if (strcmp(arg_kind, "i64") == 0) {
        arg_bits = (uint64_t)strtoll(arg_val, NULL, 10);
    } else if (strcmp(arg_kind, "f64") == 0) {
        arg_bits = f64_to_bits(strtod(arg_val, NULL));
    } else if (strcmp(arg_kind, "view_hex") == 0) {
        if (!bind_ro || !unbind_ro) {
            fprintf(stderr, "module missing wtime_aot_bind_ro_memory symbols\n");
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        size_t byte_len = 0;
        ro_buf = decode_hex(arg_val, &byte_len);
        if (!ro_buf) {
            fprintf(stderr, "invalid hex payload for view argument\n");
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        uint64_t elem_count = argc >= 7 ? strtoull(argv[6], NULL, 10) : (uint64_t)byte_len;
        if (bind_ro(inst, 1, ro_buf, byte_len) != 0) {
            fprintf(stderr, "wtime_aot_bind_ro_memory failed\n");
            free(ro_buf);
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        ro_bound = 1;
        arg_bits = elem_count;
    } else if (strcmp(arg_kind, "arr_hex") == 0) {
        size_t byte_len = 0;
        uint8_t *payload = decode_hex(arg_val, &byte_len);
        if (!payload) {
            fprintf(stderr, "invalid hex payload for array argument\n");
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        uint32_t elem_count = argc >= 7 ? (uint32_t)strtoull(argv[6], NULL, 10) : (uint32_t)byte_len;
        uint32_t padded = (uint32_t)((4 + byte_len + 3) & ~(size_t)3);
        uint32_t ptr = 0;
        if (aot_allocate(inst, call_alloc, call_export, padded, &ptr, &trap) != 0) {
            fprintf(stderr, "allocate trapped (%u)\n", (unsigned)trap);
            free(payload);
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        memcpy(mem + ptr, &elem_count, 4);
        if (byte_len > 0) memcpy(mem + ptr + 4, payload, byte_len);
        free(payload);
        arg_bits = ptr;
    } else if (strcmp(arg_kind, "text") == 0) {
        size_t slen = strlen(arg_val);
        uint32_t bytes_needed = (uint32_t)(4 + slen * 4);
        uint32_t ptr = 0;
        if (aot_allocate(inst, call_alloc, call_export, bytes_needed, &ptr, &trap) != 0) {
            fprintf(stderr, "allocate trapped (%u)\n", (unsigned)trap);
            inst_drop(inst);
            dlclose(dl);
            return 1;
        }
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t count = (uint32_t)slen;
        memcpy(mem + ptr, &count, 4);
        for (size_t i = 0; i < slen; i++) {
            uint32_t cp = (uint8_t)arg_val[i];
            memcpy(mem + ptr + 4 + i * 4, &cp, 4);
        }
        arg_bits = ptr;
    }

    uint64_t res = 0;
    int32_t rc = call_export(inst, (const uint8_t *)exp_name, strlen(exp_name), arg_bits, &res, &trap);
    if (ro_bound && unbind_ro) {
        unbind_ro(inst, 1);
        ro_bound = 0;
    }
    if (ro_buf) {
        free(ro_buf);
        ro_buf = NULL;
    }
    if (rc != 0) {
        const uint8_t *msg = NULL;
        size_t mlen = 0;
        if (trap_msg && trap_msg(trap, &msg, &mlen) == 0 && msg && mlen > 0) {
            fprintf(stderr, "trap (%u): %.*s\n", (unsigned)trap, (int)mlen, (const char *)msg);
        } else {
            fprintf(stderr, "trap (%u)\n", (unsigned)trap);
        }
        par_pool_destroy(&par_state);
        inst_drop(inst);
        dlclose(dl);
        return 3;
    }

    if (strcmp(res_kind, "unit") == 0) {
        printf("()\n");
    } else if (strcmp(res_kind, "bool") == 0) {
        printf("%s\n", (res & 1) ? "true" : "false");
    } else if (strcmp(res_kind, "u8") == 0) {
        printf("%u\n", (unsigned)(res & 0xffu));
    } else if (strcmp(res_kind, "u32") == 0) {
        printf("%" PRIu32 "\n", (uint32_t)res);
    } else if (strcmp(res_kind, "i32") == 0) {
        printf("%" PRId32 "\n", (int32_t)(uint32_t)res);
    } else if (strcmp(res_kind, "u64") == 0) {
        printf("%" PRIu64 "\n", res);
    } else if (strcmp(res_kind, "i64") == 0) {
        printf("%" PRId64 "\n", (int64_t)res);
    } else if (strcmp(res_kind, "f32") == 0) {
        printf("%.9g\n", (double)bits_to_f32((uint32_t)res));
    } else if (strcmp(res_kind, "f64") == 0) {
        printf("%.17g\n", bits_to_f64(res));
    } else if (strcmp(res_kind, "text") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        for (uint32_t i = 0; i < len; i++) {
            uint32_t cp = 0;
            memcpy(&cp, mem + ptr + 4 + i * 4, 4);
            if (cp < 0x80) putchar((int)cp);
            else if (cp < 0x800) { putchar((int)(0xc0 | (cp >> 6))); putchar((int)(0x80 | (cp & 0x3f))); }
            else if (cp < 0x10000) { putchar((int)(0xe0 | (cp >> 12))); putchar((int)(0x80 | ((cp >> 6) & 0x3f))); putchar((int)(0x80 | (cp & 0x3f))); }
            else { putchar((int)(0xf0 | (cp >> 18))); putchar((int)(0x80 | ((cp >> 12) & 0x3f))); putchar((int)(0x80 | ((cp >> 6) & 0x3f))); putchar((int)(0x80 | (cp & 0x3f))); }
        }
        putchar('\n');
    } else if (strcmp(res_kind, "u8_arr") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        printf("#[");
        for (uint32_t i = 0; i < len; i++) {
            if (i > 0) printf(", ");
            printf("%u", (unsigned)mem[ptr + 4 + i]);
        }
        printf("]\n");
    } else if (strcmp(res_kind, "u32_arr") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        uint32_t ptr = (uint32_t)res;
        uint32_t len = 0;
        memcpy(&len, mem + ptr, 4);
        printf("#[");
        for (uint32_t i = 0; i < len; i++) {
            uint32_t v = 0;
            memcpy(&v, mem + ptr + 4 + i * 4, 4);
            if (i > 0) printf(", ");
            printf("%" PRIu32, v);
        }
        printf("]\n");
    } else {
        printf("%" PRIu64 "\n", res);
    }

    if (call_finish) {
        int32_t leaked = 0;
        call_finish(inst, &leaked, &trap);
    }
    par_pool_destroy(&par_state);
    inst_drop(inst);
    dlclose(dl);
    return 0;
}
"##;

fn ensure_runner_bin(cache_dir: &Path) -> Result<PathBuf, String> {
    if cfg!(windows) {
        return Err("`squid run --aot` requires POSIX dlopen; use `squid run` or `squid build --aot` on Windows".to_string());
    }
    let runner_bin = cache_dir.join("squid-aot-runner-v4");
    if runner_bin.is_file() {
        return Ok(runner_bin);
    }
    fs::create_dir_all(cache_dir).map_err(|e| format!("Failed to create AOT cache dir: {e}"))?;
    let src_path = cache_dir.join("squid-aot-runner-v4.c");
    fs::write(&src_path, AOT_RUNNER_C).map_err(|e| format!("Failed to write AOT runner source: {e}"))?;
    let cc = ["clang", "cc", "gcc"]
        .iter()
        .copied()
        .find(|c| crate::find_in_path(c).is_some())
        .ok_or_else(|| "No C compiler (clang/cc/gcc) found for `squid run --aot`".to_string())?;
    let mut cmd = Command::new(cc);
    cmd.arg("-O2").arg(&src_path).arg("-o").arg(&runner_bin);
    if cfg!(target_os = "linux") {
        cmd.args(["-ldl", "-lpthread"]);
    } else {
        cmd.arg("-lpthread");
    }
    let out = cmd
        .output()
        .map_err(|e| format!("Failed to compile AOT runner with {cc}: {e}"))?;
    if !out.status.success() {
        return Err(format!(
            "Failed to compile AOT runner: {}",
            String::from_utf8_lossy(&out.stderr)
        ));
    }
    Ok(runner_bin)
}

fn bytes_to_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0xf) as usize] as char);
    }
    out
}

fn encode_array_payload(val: &GuestValue) -> Option<(usize, Vec<u8>)> {
    match val {
        GuestValue::ArrayU8(xs) => Some((xs.len(), xs.clone())),
        GuestValue::ArrayU32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayI32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayU64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayI64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayF32(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 4);
            for &x in xs { buf.extend_from_slice(&x.to_bits().to_le_bytes()); }
            Some((xs.len(), buf))
        }
        GuestValue::ArrayF64(xs) => {
            let mut buf = Vec::with_capacity(xs.len() * 8);
            for &x in xs { buf.extend_from_slice(&x.to_bits().to_le_bytes()); }
            Some((xs.len(), buf))
        }
        _ => None,
    }
}

fn encode_arg(param_ty: &ParamType, val: &GuestValue) -> Result<(&'static str, String, Option<String>), String> {
    if matches!(param_ty, ParamType::Value(ValueType::View(_))) {
        let (count, bytes) = encode_array_payload(val)
            .ok_or_else(|| "expected array/view value for &[T] parameter".to_string())?;
        return Ok(("view_hex", bytes_to_hex(&bytes), Some(count.to_string())));
    }
    if matches!(param_ty, ParamType::Value(ValueType::Array(_))) {
        let (count, bytes) = encode_array_payload(val)
            .ok_or_else(|| "expected array value for #[T] parameter".to_string())?;
        return Ok(("arr_hex", bytes_to_hex(&bytes), Some(count.to_string())));
    }
    match val {
        GuestValue::Unit => Ok(("unit", "0".to_string(), None)),
        GuestValue::Bool(b) => Ok(("u64", if *b { "1" } else { "0" }.to_string(), None)),
        GuestValue::U8(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::U32(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::I32(v) => Ok(("u64", (*v as u32).to_string(), None)),
        GuestValue::U64(v) => Ok(("u64", v.to_string(), None)),
        GuestValue::I64(v) => Ok(("i64", v.to_string(), None)),
        GuestValue::F32(v) => Ok(("u64", v.to_bits().to_string(), None)),
        GuestValue::F64(v) => Ok(("f64", format!("{v}"), None)),
        _ => Err("`squid run --aot` does not support this parameter type".to_string()),
    }
}

fn encode_result_kind(res: &ResultType) -> Result<&'static str, String> {
    match res {
        ResultType::Value(ValueType::Scalar(ScalarType::Unit)) => Ok("unit"),
        ResultType::Value(ValueType::Scalar(ScalarType::Bool)) => Ok("bool"),
        ResultType::Value(ValueType::Scalar(ScalarType::U8)) => Ok("u8"),
        ResultType::Value(ValueType::Scalar(ScalarType::U32)) => Ok("u32"),
        ResultType::Value(ValueType::Scalar(ScalarType::I32)) => Ok("i32"),
        ResultType::Value(ValueType::Scalar(ScalarType::U64)) => Ok("u64"),
        ResultType::Value(ValueType::Scalar(ScalarType::I64)) => Ok("i64"),
        ResultType::Value(ValueType::Scalar(ScalarType::F32)) => Ok("f32"),
        ResultType::Value(ValueType::Scalar(ScalarType::F64)) => Ok("f64"),
        ResultType::Value(ValueType::Array(ArrayType::U8)) => Ok("u8_arr"),
        ResultType::Value(ValueType::Array(ArrayType::U32)) => Ok("u32_arr"),
        _ => Err(format!("`squid run --aot` does not yet format result type `{res}`; omit --aot")),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AotOptTier {
    Fast,
    Peak,
}

impl AotOptTier {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw {
            "fast" => Ok(Self::Fast),
            "peak" => Ok(Self::Peak),
            other => Err(format!(
                "Invalid --opt tier `{other}` (expected `fast` or `peak`)"
            )),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AotBuildOptions {
    pub opt: Option<AotOptTier>,
    pub backend: Option<String>,
    pub guard_pages: bool,
    pub pgo_gen: Option<String>,
    pub pgo_use: Option<String>,
    pub target_cpu: Option<String>,
    pub c_opt: Option<String>,
}

impl AotBuildOptions {
    pub fn effective_backend(&self) -> String {
        if let Some(ref b) = self.backend {
            return b.clone();
        }
        if self.opt == Some(AotOptTier::Peak) {
            return "c".to_string();
        }
        if cfg!(target_arch = "x86_64") {
            "x64".to_string()
        } else if cfg!(target_arch = "aarch64") {
            "aarch64".to_string()
        } else {
            "c".to_string()
        }
    }

    pub fn tier_label(&self) -> &'static str {
        if self.effective_backend() == "c" {
            "peak/c"
        } else {
            "fast"
        }
    }
}

pub fn resolve_wtime_aot_build_args(opts: &AotBuildOptions) -> Result<Vec<String>, String> {
    let backend = opts.effective_backend();
    if opts.pgo_gen.is_some() && opts.pgo_use.is_some() {
        return Err("--pgo-gen and --pgo-use cannot be combined".to_string());
    }
    if backend == "c" && (opts.pgo_gen.is_some() || opts.pgo_use.is_some()) {
        return Err(
            "--pgo-gen/--pgo-use require --opt=fast (x64/aarch64) and cannot be combined with --opt=peak (--backend c)"
                .to_string(),
        );
    }
    if opts.c_opt.is_some() && backend != "c" {
        return Err("--c-opt requires --opt=peak or --backend c".to_string());
    }
    let mut args = vec![
        "--cdylib".to_string(),
        "--backend".to_string(),
        backend.clone(),
    ];
    if matches!(backend.as_str(), "x64" | "aarch64") || opts.guard_pages {
        args.push("--guard-pages".to_string());
    }
    if backend == "c" {
        args.push("--c-opt".to_string());
        args.push(opts.c_opt.clone().unwrap_or_else(|| "O2".to_string()));
    }
    if let Some(ref cpu) = opts.target_cpu {
        args.push("--target-cpu".to_string());
        args.push(cpu.clone());
    }
    if let Some(ref pg) = opts.pgo_gen {
        args.push("--pgo-gen".to_string());
        args.push(pg.clone());
    }
    if let Some(ref pu) = opts.pgo_use {
        args.push("--pgo-use".to_string());
        args.push(pu.clone());
    }
    Ok(args)
}

pub fn build_aot_cdylib(
    tc: &Toolchain,
    wasm_path: &Path,
    opts: &AotBuildOptions,
) -> Result<PathBuf, String> {
    let aot_bin = tc
        .wtime_aot
        .as_deref()
        .ok_or_else(|| "wtime-aot binary not found alongside squid".to_string())?;
    let aot_args = resolve_wtime_aot_build_args(opts)?;
    let cache_dir = env::temp_dir().join("squid-aot-cache");
    fs::create_dir_all(&cache_dir).map_err(|e| format!("Failed to create AOT cache dir: {e}"))?;

    let mut aot_cmd = Command::new(aot_bin);
    aot_cmd
        .arg("build")
        .arg(wasm_path)
        .arg("--cache")
        .arg(&cache_dir)
        .args(&aot_args);
    let aot_out = aot_cmd
        .output()
        .map_err(|e| format!("Failed to run wtime-aot: {e}"))?;
    if !aot_out.status.success() {
        return Err(format!(
            "wtime-aot failed: {}",
            String::from_utf8_lossy(&aot_out.stderr).trim()
        ));
    }
    let lib_path = String::from_utf8_lossy(&aot_out.stdout)
        .lines()
        .last()
        .unwrap_or("")
        .trim()
        .to_string();
    let path = PathBuf::from(&lib_path);
    if lib_path.is_empty() || !path.is_file() {
        return Err(format!(
            "wtime-aot did not produce a shared library path: {lib_path:?}"
        ));
    }
    Ok(path)
}

pub fn run_aot_cached(
    tc: &Toolchain,
    wasm_bytes: &[u8],
    export_name: &str,
    param_ty: &ParamType,
    arg: &GuestValue,
    result_ty: &ResultType,
    opts: &AotBuildOptions,
) -> Result<i32, String> {
    let (arg_kind, arg_str, extra_arg) = encode_arg(param_ty, arg)?;
    let res_kind = encode_result_kind(result_ty)?;

    let cache_dir = env::temp_dir().join("squid-aot-cache");
    let runner_bin = ensure_runner_bin(&cache_dir)?;

    let tmp_wasm = crate::make_temp_wasm("aot-run");
    fs::write(&tmp_wasm, wasm_bytes).map_err(|e| format!("Failed to write temp wasm: {e}"))?;
    let build_res = build_aot_cdylib(tc, &tmp_wasm, opts);
    let _ = fs::remove_file(&tmp_wasm);
    let lib_path = build_res?;

    let mut run_cmd = Command::new(&runner_bin);
    run_cmd
        .arg(&lib_path)
        .arg(export_name)
        .arg(arg_kind)
        .arg(res_kind)
        .arg(&arg_str);
    if let Some(extra) = extra_arg {
        run_cmd.arg(extra);
    }
    let status = run_cmd
        .status()
        .map_err(|e| format!("Failed to execute AOT runner: {e}"))?;
    Ok(status.code().unwrap_or(1))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_opt_tiers() {
        assert_eq!(AotOptTier::parse("fast").unwrap(), AotOptTier::Fast);
        assert_eq!(AotOptTier::parse("peak").unwrap(), AotOptTier::Peak);
        assert!(AotOptTier::parse("ultra").is_err());
    }

    #[test]
    fn resolve_peak_args_uses_c_backend_with_o2() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            target_cpu: Some("native".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert_eq!(
            args,
            vec![
                "--cdylib",
                "--backend",
                "c",
                "--c-opt",
                "O2",
                "--target-cpu",
                "native",
            ]
        );
    }

    #[test]
    fn resolve_peak_args_allows_guard_pages() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            guard_pages: true,
            c_opt: Some("O3".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert_eq!(
            args,
            vec!["--cdylib", "--backend", "c", "--guard-pages", "--c-opt", "O3"]
        );
    }

    #[test]
    fn resolve_fast_args_uses_native_backend_with_guard_pages_and_pgo() {
        let opts = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            pgo_use: Some("/tmp/prof.wtpgo".to_string()),
            ..Default::default()
        };
        let args = resolve_wtime_aot_build_args(&opts).unwrap();
        assert!(args.contains(&"--cdylib".to_string()));
        assert!(args.contains(&"--guard-pages".to_string()));
        assert!(args.contains(&"--pgo-use".to_string()));
        assert!(args.contains(&"/tmp/prof.wtpgo".to_string()));
    }

    #[test]
    fn resolve_rejects_incompatible_flags() {
        let peak_pgo = AotBuildOptions {
            opt: Some(AotOptTier::Peak),
            pgo_gen: Some("/tmp/a.wtpgo".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&peak_pgo).is_err());

        let fast_copt = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            c_opt: Some("O2".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&fast_copt).is_err());

        let both_pgo = AotBuildOptions {
            opt: Some(AotOptTier::Fast),
            pgo_gen: Some("/tmp/a.wtpgo".to_string()),
            pgo_use: Some("/tmp/b.wtpgo".to_string()),
            ..Default::default()
        };
        assert!(resolve_wtime_aot_build_args(&both_pgo).is_err());
    }
}
