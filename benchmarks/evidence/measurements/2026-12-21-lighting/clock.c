// Linux timing probe for the separate eight-worker diagnostic only.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static int (*real_time)(clockid_t, struct timespec *);
static void *(*real_map)(void *, size_t, int, int, int, off_t);
static pid_t parent;
static uint64_t clocks[65536], opening;
static unsigned count;

static uint64_t ns(struct timespec t) { return t.tv_sec * 1000000000ull + t.tv_nsec; }

__attribute__((constructor)) static void init(void) {
    real_time = dlsym(RTLD_NEXT, "clock_gettime");
    real_map = dlsym(RTLD_NEXT, "mmap");
    parent = getpid();
}

int clock_gettime(clockid_t id, struct timespec *t) {
    int r = real_time(id, t);
    if (!r && id == CLOCK_MONOTONIC && count < 65536)
        clocks[count++] = ns(*t);
    return r;
}

void *mmap(void *p, size_t n, int prot, int flags, int fd, off_t offset) {
    // One sync buffer plus eight worker lanes, each 64 MiB, and the pool header.
    if ((flags & MAP_SHARED) && n > (576u << 20) && n < (578u << 20)) {
        struct timespec t;
        real_time(CLOCK_MONOTONIC, &t);
        opening = ns(t);
    }
    return real_map(p, n, prot, flags, fd, offset);
}

__attribute__((destructor)) static void finish(void) {
    if (getpid() == parent) {
        fprintf(stderr, "%llu", (unsigned long long)opening);
        for (unsigned i = 0; i < count; i++)
            fprintf(stderr, " %llu", (unsigned long long)clocks[i]);
        fputc('\n', stderr);
    }
}
