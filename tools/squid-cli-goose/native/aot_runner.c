#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#define dlsym GetProcAddress
#define dlclose FreeLibrary
#else
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
#endif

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
typedef int32_t (*fn_get_global)(void *, const uint8_t *, size_t, uint64_t *, uint8_t *);
typedef int32_t (*fn_call_finish)(void *, int32_t *, uint8_t *);
typedef void (*fn_mem_data)(void *, uint8_t **, size_t *);
typedef void (*fn_active_mem_data)(ActiveCall *, uint8_t **, size_t *);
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

#ifndef _WIN32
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
#endif

typedef struct {
    int32_t par_imp_idx;
    int32_t trace_imp_idx;
    fn_active_mem_data active_mem_data;
    fn_pure_worker call_worker;
    uint32_t num_threads;
#ifndef _WIN32
    int pool_init;
    ParPool pool;
#endif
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

#ifdef _WIN32
static void CALLBACK par_worker(PTP_CALLBACK_INSTANCE instance, void *job, PTP_WORK work) {
    (void)instance;
    (void)work;
    run_par_chunks(job);
}
static void par_pool_destroy(ParHostState *st) { (void)st; }
#else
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

#endif

static void write_scalar(FILE *stream, uint32_t cp) {
    if ((cp >= 0xd800 && cp <= 0xdfff) || cp > 0x10ffff) cp = 0xfffd;
    if (cp < 0x80) {
        fputc((int)cp, stream);
        return;
    }
    if (cp < 0x800) {
        fputc(0xc0 | (cp >> 6), stream);
    } else {
        if (cp < 0x10000) {
            fputc(0xe0 | (cp >> 12), stream);
        } else {
            fputc(0xf0 | (cp >> 18), stream);
            fputc(0x80 | ((cp >> 12) & 0x3f), stream);
        }
        fputc(0x80 | ((cp >> 6) & 0x3f), stream);
    }
    fputc(0x80 | (cp & 0x3f), stream);
}

static int32_t host_cb(void *user_ctx, ActiveCall *ac, uint32_t imp_idx,
                       uint64_t tok, uint64_t arg_bits, uint64_t *ret_out) {
    (void)tok;
    ParHostState *st = (ParHostState *)user_ctx;
    if (!st || !ac || !st->active_mem_data) return 1;
    uint8_t *mem = NULL;
    size_t mlen = 0;
    st->active_mem_data(ac, &mem, &mlen);
    size_t offset = (uint32_t)arg_bits;
    if (!mem || offset > mlen) return 1;
    if ((int32_t)imp_idx == st->trace_imp_idx) {
        size_t count = (uint32_t)(arg_bits >> 32);
        if (count > (mlen - offset) / 4) return 1;
        for (size_t i = 0; i < count; ++i) {
            const uint8_t *p = mem + offset + i * 4;
            write_scalar(stderr, p[0] | (uint32_t)p[1] << 8 |
                                 (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24);
        }
        fputc('\n', stderr);
        return ferror(stderr) != 0;
    }
    if ((int32_t)imp_idx != st->par_imp_idx || !st->call_worker || mlen - offset < 12) return 1;
    uint32_t desc_ptr = (uint32_t)offset;
    uint32_t slot = 0, total_len = 0, chunk_count = 0;
    memcpy(&slot, mem + offset, 4);
    memcpy(&total_len, mem + offset + 4, 4);
    memcpy(&chunk_count, mem + offset + 8, 4);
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
#ifdef _WIN32
        PTP_WORK work = CreateThreadpoolWork(par_worker, &job, NULL);
        if (work) {
            for (uint32_t i = 1; i < threads; i++) SubmitThreadpoolWork(work);
        }
        run_par_chunks(&job);
        if (work) {
            WaitForThreadpoolWorkCallbacks(work, FALSE);
            CloseThreadpoolWork(work);
        }
#else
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
#endif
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
#ifdef _WIN32
    long n = GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
#endif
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

// wtime_aot_get_global returns the physical Wasm type alongside the bits.
static int raw_scalar_kind(const char *kind) {
    if (strcmp(kind, "raw_i32") == 0) return 0;
    if (strcmp(kind, "raw_i64") == 0) return 1;
    if (strcmp(kind, "raw_f32") == 0) return 2;
    if (strcmp(kind, "raw_f64") == 0) return 3;
    return -1;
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

#ifdef _WIN32
    HMODULE dl = LoadLibraryA(lib_path);
    if (!dl) {
        fprintf(stderr, "LoadLibrary(%s) failed (%lu)\n", lib_path, GetLastError());
        return 1;
    }
#else
    void *dl = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
    if (!dl) {
        fprintf(stderr, "dlopen(%s): %s\n", lib_path, dlerror());
        return 1;
    }
#endif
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
    par_state.trace_imp_idx = -1;
    par_state.active_mem_data = (fn_active_mem_data)dlsym(dl, "wtime_aot_active_mem_data");
    par_state.call_worker = pure_worker;
    par_state.num_threads = resolve_par_threads();
    if (imp_count && imp_name) {
        uint32_t nimp = imp_count();
        for (uint32_t ii = 0; ii < nimp; ii++) {
            const uint8_t *mp = NULL, *np = NULL;
            size_t ml = 0, nl = 0;
            if (imp_name(ii, &mp, &ml, &np, &nl) != 0) continue;
            if (ml == 9 && memcmp(mp, "squid:par", 9) == 0 &&
                nl == 8 && memcmp(np, "dispatch", 8) == 0) {
                par_state.par_imp_idx = (int32_t)ii;
            } else if (ml == 11 && memcmp(mp, "squid:debug", 11) == 0 &&
                       nl == 12 && memcmp(np, "trace_packed", 12) == 0) {
                par_state.trace_imp_idx = (int32_t)ii;
            }
        }
    }

    uint8_t trap = 0;
    int callbacks = par_state.par_imp_idx >= 0 || par_state.trace_imp_idx >= 0;
    void *inst = inst_new(callbacks ? &par_state : NULL, callbacks ? host_cb : NULL, 0, &trap);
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
    int global = strcmp(arg_kind, "global") == 0;
    int scalar = raw_scalar_kind(res_kind);
    int32_t rc = 0;
    if (global) {
        fn_get_global get_global = (fn_get_global)dlsym(dl, "wtime_aot_get_global");
        uint8_t kind = 0;
        if (!get_global || scalar < 0 ||
            get_global(inst, (const uint8_t *)exp_name, strlen(exp_name), &res, &kind) != 0 ||
            kind != scalar) {
            fprintf(stderr, "missing or incompatible AOT global '%s'\n", exp_name);
            par_pool_destroy(&par_state);
            inst_drop(inst);
            dlclose(dl);
            return 2;
        }
    } else {
        rc = call_export(inst, (const uint8_t *)exp_name, strlen(exp_name), arg_bits, &res, &trap);
    }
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

    if (scalar >= 0) {
        uint8_t bytes[8];
        for (size_t i = 0; i < sizeof(bytes); ++i) bytes[i] = (uint8_t)(res >> (8 * i));
#ifdef _WIN32
        if (_setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
#endif
        if (fwrite(bytes, 1, sizeof(bytes), stdout) != sizeof(bytes)) return 1;
    } else if (strcmp(res_kind, "test_report") == 0 || strcmp(res_kind, "raw_u32_arr") == 0 ||
               strcmp(res_kind, "raw_u8_arr") == 0) {
        uint8_t *mem = NULL;
        size_t mlen = 0;
        mem_data(inst, &mem, &mlen);
        size_t ptr = (uint32_t)res;
        size_t width = strcmp(res_kind, "raw_u8_arr") == 0 ? 1 : 4;
        uint32_t count = 0;
        if (!mem || !ptr || ptr % 4 || ptr > mlen || mlen - ptr < 4) return 1;
        memcpy(&count, mem + ptr, 4);
        if (count > (mlen - ptr - 4) / width) return 1;
#ifdef _WIN32
        if (_setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
#endif
        if (fwrite(mem + ptr + 4, width, count, stdout) != count) return 1;
    } else if (strcmp(res_kind, "unit") == 0) {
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
            write_scalar(stdout, cp);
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

    if (!global && call_finish) {
        int32_t leaked = 0;
        call_finish(inst, &leaked, &trap);
    }
    par_pool_destroy(&par_state);
    inst_drop(inst);
    dlclose(dl);
    return 0;
}
