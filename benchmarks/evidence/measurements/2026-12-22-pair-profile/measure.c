// Linux user-space hardware counters for one thread. Link with -ldl.
#define _GNU_SOURCE
#include <assert.h>
#include <dlfcn.h>
#include <inttypes.h>
#include <linux/perf_event.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

struct guest {
    const char *path;
    void *state;
    int (*call)(void *, const char *, size_t, uint64_t, uint64_t *, uint8_t *);
    void (*mem)(void *, void **, size_t *);
};

static uint32_t call(struct guest *g, const char *name, size_t len, uint64_t arg) {
    uint8_t trap = 0;
    uint64_t result = 0;
    int rc = g->call(g->state, name, len, arg, &result, &trap);
    assert(!rc && !trap);
    return result;
}

static struct guest load(const char *path) {
    void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        fprintf(stderr, "%s\n", dlerror());
        exit(1);
    }
    void *(*create)(void *, void *, uint64_t, uint8_t *) = dlsym(h, "wtime_aot_new");
    uint8_t trap = 0;
    struct guest g = {path, create(NULL, NULL, 0, &trap), dlsym(h, "wtime_aot_call_export"),
                      dlsym(h, "wtime_aot_mem_data")};
    assert(g.state && !trap && g.call && g.mem);
    return g;
}

static int counter(int group, int event) {
    struct perf_event_attr a = {.type = PERF_TYPE_HARDWARE,
                                .size = sizeof(a),
                                .config = event,
                                .exclude_kernel = 1,
                                .exclude_hv = 1,
                                .read_format = PERF_FORMAT_GROUP | PERF_FORMAT_TOTAL_TIME_ENABLED |
                                               PERF_FORMAT_TOTAL_TIME_RUNNING};
    int fd = syscall(SYS_perf_event_open, &a, 0, -1, group, 0);
    if (fd < 0) {
        perror("perf_event_open");
        exit(1);
    }
    return fd;
}

struct counts {
    uint64_t nr, enabled, running, cycles, ins, branches, misses;
};

static struct counts read_counts(int fd) {
    struct counts v;
    ssize_t size = read(fd, &v, sizeof(v));
    assert(size == sizeof(v) && v.nr == 4);
    return v;
}

static uint64_t ns(int clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return 1000000000ULL * t.tv_sec + t.tv_nsec;
}

int main(int argc, char **argv) {
    assert(argc >= 4);
    int cases = argc - 3;
    uint32_t n = atoi(argv[1]);
    int rounds = atoi(argv[2]);
    struct guest guests[cases];
    for (int i = 0; i < cases; i++)
        guests[i] = load(argv[i + 3]);
    uint32_t expect = (uint64_t)n * (n + 1) / 2;
    if (n)
        expect += n - 1;
    int fd = counter(-1, PERF_COUNT_HW_CPU_CYCLES);
    counter(fd, PERF_COUNT_HW_INSTRUCTIONS);
    counter(fd, PERF_COUNT_HW_BRANCH_INSTRUCTIONS);
    counter(fd, PERF_COUNT_HW_BRANCH_MISSES);
    for (int r = 0; r < rounds + 12; r++) {
        for (int j = 0; j < cases; j++) {
            int k = j;
            if ((r / cases) % 2)
                k = cases - 1 - j;
            struct guest *g = &guests[(r + k) % cases];
            call(g, "squid:reset", 11, 0);
            size_t bytes = 4ULL * (n + 1), len;
            uint32_t arg = call(g, "squid:allocate", 14, bytes);
            void *mem;
            g->mem(g->state, &mem, &len);
            assert(arg + bytes <= len);
            uint32_t *p = (uint32_t *)((char *)mem + arg);
            p[0] = n;
            for (uint32_t i = 0; i < n; i++)
                p[i + 1] = i;
#ifdef SHUFFLE
            uint32_t seed = 142;
            for (uint32_t t = n; t > 1; --t) {
                seed = 1664525u * seed + 1013904223u;
                uint32_t j = 1u + seed % t;
                uint32_t x = p[t];
                p[t] = p[j];
                p[j] = x;
            }
#endif
            uint64_t wall = ns(CLOCK_MONOTONIC_RAW), cpu = ns(CLOCK_THREAD_CPUTIME_ID);
            struct counts a = read_counts(fd);
            uint32_t got = call(g, "stats", 5, arg);
            struct counts b = read_counts(fd);
            cpu = ns(CLOCK_THREAD_CPUTIME_ID) - cpu;
            wall = ns(CLOCK_MONOTONIC_RAW) - wall;
            assert(got == expect);
            assert(call(g, "squid:finish_invocation", 23, 0) == 0);
            if (r >= 12) {
                assert(b.running > a.running && b.enabled - a.enabled == b.running - a.running);
                printf("%d,%s,%u,%lu,%lu,%lu,%lu,%lu,%lu\n", r - 12, g->path, n, wall, cpu,
                       b.cycles - a.cycles, b.ins - a.ins, b.branches - a.branches,
                       b.misses - a.misses);
            }
        }
    }
}
