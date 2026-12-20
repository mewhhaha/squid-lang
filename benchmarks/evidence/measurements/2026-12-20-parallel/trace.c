// Linux linker probe for the persistent worker queue. Use only in separate trace runs.
#include <stdint.h>
#include <stdio.h>
#include <stdbool.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <assert.h>

void __real_squid_persist_set_workers(uint64_t, uint32_t);
int64_t __real_squid_persist_claim(uint64_t);
int64_t __real_squid_persist_wait_batch(uint64_t, uint32_t, uint32_t, uint32_t);
bool __real_squid_persist_publish(uint64_t, uint32_t, uint32_t, const uint8_t *, uint64_t);

static uint64_t zero, start, cpu_start, waited;
static uint32_t current;

static uint64_t micros(clockid_t clock) {
    struct timespec time;
    clock_gettime(clock, &time);
    return time.tv_sec * 1000000ULL + time.tv_nsec / 1000;
}

void __wrap_squid_persist_set_workers(uint64_t queue, uint32_t workers) {
    __real_squid_persist_set_workers(queue, workers);
    zero = micros(CLOCK_MONOTONIC);
}

int64_t __wrap_squid_persist_claim(uint64_t queue) {
    int64_t unit = __real_squid_persist_claim(queue);
    start = micros(CLOCK_MONOTONIC);
    cpu_start = micros(CLOCK_THREAD_CPUTIME_ID);
    current = unit;
    waited = 0;
    return unit;
}

int64_t __wrap_squid_persist_wait_batch(uint64_t queue, uint32_t id, uint32_t seq, uint32_t binding) {
    uint64_t before = micros(CLOCK_MONOTONIC);
    int64_t result = __real_squid_persist_wait_batch(queue, id, seq, binding);
    uint64_t duration = micros(CLOCK_MONOTONIC) - before;
    waited += duration;
    dprintf(2, "wait %u %u %lu %u\n", current, id, duration, binding);
    return result;
}

bool __wrap_squid_persist_publish(uint64_t queue, uint32_t id, uint32_t kind, const uint8_t *bytes, uint64_t n) {
    bool result = __real_squid_persist_publish(queue, id, kind, bytes, n);
    if (!zero || kind != 2 || !result) return result;
    uint64_t end = micros(CLOCK_MONOTONIC);
    uint64_t cpu = micros(CLOCK_THREAD_CPUTIME_ID) - cpu_start;
    // The execution Core prefix ends in three little-endian u64 CPU counters and a flag.
    uint32_t prefix;
    uint64_t work[3];
    assert(id == current && n >= 64);
    memcpy(&prefix, bytes, 4);
    assert(prefix >= 25 && 64ULL + prefix <= n);
    memcpy(work, bytes + 64 + prefix - 25, sizeof(work));
    dprintf(2, "unit %u %d %lu %lu %lu %lu %lu %lu %lu\n", id, getpid(),
            start - zero, end - zero, cpu, waited, work[0], work[1], work[2]);
    return result;
}
