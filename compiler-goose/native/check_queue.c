#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <errno.h>
#ifndef ENOTSUP
#define ENOTSUP ENOSYS
#endif
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __linux__
#include <limits.h>
#include <linux/futex.h>
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
extern uint64_t squid_clock_ns(void);
#endif

/* Inherited by the fixed fork group. The graph and packet descriptors are
 * shared, while the arena commits pages only as producers publish bytes. */
#ifdef __linux__
enum {
    PERSIST_MAX_NODES = 16384,
    PERSIST_MAX_BATCHES = 8,
    PERSIST_WAIT_NS = 20 * 1000 * 1000,
};
/* Demand-paged virtual reservation: untouched pages consume zero RSS. */
static const size_t PERSIST_ARENA_CAPACITY = (size_t)2 * 1024 * 1024 * 1024;
static const uint64_t persist_timeout = UINT64_C(15000000000);

struct persist_packet {
    uint64_t offset;
    uint64_t length;
    _Atomic bool ready;
};
struct persist_node {
    struct persist_packet packets[3]; /* final interface, Core, latest declarations */
    struct persist_packet batches[PERSIST_MAX_BATCHES];
    _Atomic uint32_t batch_count;
    _Atomic uint32_t wanted_binding;
    uint32_t priority;
    uint32_t pending;
    uint32_t full_pending;
    uint32_t consumers;
    pid_t owner;
    bool configured;
    bool finished;
    bool claimed;
};
struct persist_queue {
    pthread_mutex_t mutex;
    _Atomic uint32_t generation;
    _Atomic uint32_t waiters;
    _Atomic uint32_t sleeping_waiters;
    uint64_t deadline;
    size_t map_length;
    uint64_t arena_used;
    uint32_t count;
    uint32_t edge_words;
    uint32_t configured;
    uint32_t active;
    uint32_t finished;
    uint32_t ready_len;
    uint32_t early_len;
    uint32_t max_sleepers;
    uint32_t worker_width;
    _Atomic uint32_t ready_approx;
    uint32_t core_head;
    uint32_t core_tail;
    _Atomic int failure;
    _Atomic uint32_t refs;
    bool sealed;
    struct persist_node nodes[];
};

static struct persist_queue *persist_queue(uint64_t handle) {
    return (struct persist_queue *)(uintptr_t)handle;
}

static uint32_t *persist_heap(struct persist_queue *queue) {
    size_t end = offsetof(struct persist_queue, nodes) +
                 queue->count * sizeof(struct persist_node);
    return (uint32_t *)((uint8_t *)queue + (end + 7) / 8 * 8);
}

static uint32_t *persist_early_heap(struct persist_queue *queue) {
    size_t end = offsetof(struct persist_queue, nodes) +
                 queue->count * sizeof(struct persist_node);
    size_t heap_end = (end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    return (uint32_t *)((uint8_t *)queue + (heap_end + 7) / 8 * 8);
}

static uint32_t *persist_core_queue(struct persist_queue *queue) {
    size_t end = offsetof(struct persist_queue, nodes) +
                 queue->count * sizeof(struct persist_node);
    size_t heap_end = (end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    size_t early_end = (heap_end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    return (uint32_t *)((uint8_t *)queue + (early_end + 7) / 8 * 8);
}

static uint64_t *persist_edges(struct persist_queue *queue) {
    size_t end = offsetof(struct persist_queue, nodes) +
                 queue->count * sizeof(struct persist_node);
    size_t heap_end = (end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    size_t early_end = (heap_end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    size_t core_end = (early_end + 7) / 8 * 8 + queue->count * sizeof(uint32_t);
    return (uint64_t *)((uint8_t *)queue + (core_end + 7) / 8 * 8);
}

static uint8_t *persist_arena(struct persist_queue *queue) {
    return (uint8_t *)(persist_edges(queue) + queue->count * queue->edge_words);
}

static bool persist_higher(const struct persist_queue *queue, uint32_t a, uint32_t b) {
    uint32_t pa = queue->nodes[a].priority;
    uint32_t pb = queue->nodes[b].priority;
    return pa > pb || (pa == pb && a < b);
}

static void persist_heap_push_to(struct persist_queue *queue, uint32_t *heap, uint32_t *len_ptr, uint32_t idx) {
    uint32_t pos = (*len_ptr)++;
    while (pos > 0) {
        uint32_t parent = (pos - 1) >> 1;
        if (!persist_higher(queue, idx, heap[parent])) break;
        heap[pos] = heap[parent];
        pos = parent;
    }
    heap[pos] = idx;
}

static uint32_t persist_heap_pop_from(struct persist_queue *queue, uint32_t *heap, uint32_t *len_ptr) {
    uint32_t top = heap[0];
    uint32_t last = heap[--(*len_ptr)];
    uint32_t n = *len_ptr;
    if (n > 0) {
        uint32_t pos = 0;
        for (;;) {
            uint32_t left = (pos << 1) + 1;
            if (left >= n) break;
            uint32_t best = left;
            uint32_t right = left + 1;
            if (right < n && persist_higher(queue, heap[right], heap[left])) best = right;
            if (!persist_higher(queue, heap[best], last)) break;
            heap[pos] = heap[best];
            pos = best;
        }
        heap[pos] = last;
    }
    return top;
}

static void persist_heap_push(struct persist_queue *queue, uint32_t idx) {
    persist_heap_push_to(queue, persist_heap(queue), &queue->ready_len, idx);
    atomic_store_explicit(&queue->ready_approx, queue->ready_len, memory_order_relaxed);
}

static void persist_early_push(struct persist_queue *queue, uint32_t idx) {
    persist_heap_push_to(queue, persist_early_heap(queue), &queue->early_len, idx);
}

static void persist_notify(struct persist_queue *queue) {
    atomic_fetch_add_explicit(&queue->generation, 1, memory_order_release);
    if (atomic_load_explicit(&queue->waiters, memory_order_acquire) != 0) {
        (void)syscall(SYS_futex, &queue->generation, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
    }
}

static int persist_lock(struct persist_queue *queue) {
    int error = pthread_mutex_lock(&queue->mutex);
    if (error == EOWNERDEAD) {
        atomic_store_explicit(&queue->failure, EOWNERDEAD, memory_order_release);
        int recovered = pthread_mutex_consistent(&queue->mutex);
        persist_notify(queue);
        if (recovered != 0) {
            pthread_mutex_unlock(&queue->mutex);
            return recovered;
        }
        return 0;
    }
    return error;
}

static void persist_fail_locked(struct persist_queue *queue, int error) {
    if (atomic_load_explicit(&queue->failure, memory_order_relaxed) == 0) {
        atomic_store_explicit(&queue->failure, error, memory_order_release);
    }
    persist_notify(queue);
}

static bool mark_core_threads(cpu_set_t *seen, int cpu) {
    char path[128];
    int len = snprintf(path, sizeof(path), "/sys/devices/system/cpu/cpu%d/topology/thread_siblings_list", cpu);
    if (len <= 0 || (size_t)len >= sizeof(path)) return false;
    FILE *file = fopen(path, "r");
    if (!file) return false;
    char list[512];
    bool complete = fgets(list, sizeof(list), file) != NULL;
    fclose(file);
    if (!complete || strchr(list, '\n') == NULL) return false;
    const char *at = list;
    for (;;) {
        char *end;
        unsigned long first = strtoul(at, &end, 10);
        if (end == at) return false;
        unsigned long last = first;
        if (*end == '-') {
            at = end + 1;
            last = strtoul(at, &end, 10);
            if (end == at || last < first) return false;
        }
        if (*end != ',' && *end != '\n') return false;
        for (unsigned long i = first; i <= last && i < CPU_SETSIZE; ++i)
            CPU_SET((int)i, seen);
        if (*end == '\n') return CPU_ISSET(cpu, seen);
        at = end + 1;
    }
}

uint8_t squid_available_workers(void) {
    cpu_set_t cpus;
    if (sched_getaffinity(0, sizeof(cpus), &cpus) < 0) return 1;
    int count = CPU_COUNT(&cpus);
    if (count < 2) return 1;
    if (count > 16) count = 16;
    // The coordinator and workers share execution resources. Count each
    // physical core with a runnable sibling once for the automatic width.
    // Containers without topology files retain the logical CPU limit.
    cpu_set_t seen;
    CPU_ZERO(&seen);
    int cores = 0;
    for (int cpu = 0; cpu < CPU_SETSIZE; ++cpu) {
        if (!CPU_ISSET(cpu, &cpus) || CPU_ISSET(cpu, &seen)) continue;
        if (!mark_core_threads(&seen, cpu)) return (uint8_t)count;
        if (++cores == 16) break;
    }
    // With SMT siblings available, demand-driven checking and deduplicated
    // emission scale cleanly up to 1.5x physical cores (capped at logical CPUs
    // and 16 workers), leaving headroom for the coordinator process.
    int target = (count > cores) ? (cores + cores / 2) : cores;
    if (target > count) target = count;
    if (target > 16) target = 16;
    return (uint8_t)target;
}

// These unreaped children belong to the current build. Abort all siblings
// before joining, including a lane that stopped while outside the queue.
void squid_persist_kill_child(uint32_t pid) {
    if (pid > 0) (void)kill((pid_t)pid, SIGKILL);
}

uint64_t squid_persist_open(uint32_t count) {
    if (count == 0 || count > PERSIST_MAX_NODES) return 0;
    uint32_t words = (count + 63) / 64;
    size_t end = offsetof(struct persist_queue, nodes) + count * sizeof(struct persist_node);
    size_t heap_end = (end + 7) / 8 * 8 + count * sizeof(uint32_t);
    size_t early_end = (heap_end + 7) / 8 * 8 + count * sizeof(uint32_t);
    size_t core_end = (early_end + 7) / 8 * 8 + count * sizeof(uint32_t);
    size_t graph_bytes = (core_end + 7) / 8 * 8 + count * words * sizeof(uint64_t);
    size_t map_length = graph_bytes + PERSIST_ARENA_CAPACITY;
    struct persist_queue *queue = mmap(NULL, map_length, PROT_READ | PROT_WRITE,
                                      MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (queue == MAP_FAILED) return 0;
#ifdef MADV_HUGEPAGE
    if (count >= 16) {
        uintptr_t arena_start = (uintptr_t)queue + graph_bytes;
        uintptr_t huge_mask = (uintptr_t)(2 * 1024 * 1024 - 1);
        uintptr_t aligned = (arena_start + huge_mask) & ~huge_mask;
        uintptr_t map_end = (uintptr_t)queue + map_length;
        if (aligned < map_end) {
            (void)madvise((void *)aligned, map_end - aligned, MADV_HUGEPAGE);
        }
    }
#endif

    pthread_mutexattr_t attrs;
    int error = pthread_mutexattr_init(&attrs);
    if (error == 0) {
        error = pthread_mutexattr_setpshared(&attrs, PTHREAD_PROCESS_SHARED);
        if (error == 0) error = pthread_mutexattr_setrobust(&attrs, PTHREAD_MUTEX_ROBUST);
        if (error == 0) error = pthread_mutex_init(&queue->mutex, &attrs);
        pthread_mutexattr_destroy(&attrs);
    }
    if (error != 0) {
        munmap(queue, map_length);
        return 0;
    }

    atomic_init(&queue->generation, 0);
    atomic_init(&queue->waiters, 0);
    atomic_init(&queue->sleeping_waiters, 0);
    atomic_init(&queue->ready_approx, 0);
    atomic_init(&queue->failure, 0);
    atomic_init(&queue->refs, 1);
    queue->map_length = map_length;
    queue->count = count;
    queue->edge_words = words;
    queue->max_sleepers = 4;
    queue->worker_width = 8;
    return (uint64_t)(uintptr_t)queue;
}

void squid_persist_set_workers(uint64_t h, uint32_t workers) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || persist_lock(queue) != 0) return;
    queue->worker_width = workers > 0 ? workers : 1;
    queue->max_sleepers = workers > 2 ? (workers / 2) : 1;
    pthread_mutex_unlock(&queue->mutex);
}

bool squid_persist_should_early(uint64_t h, uint32_t id) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count) return false;
    return atomic_load_explicit(&queue->waiters, memory_order_relaxed) > 0 ||
           atomic_load_explicit(&queue->ready_approx, memory_order_relaxed) < 2;
}

static bool configure_node(uint64_t h, uint32_t id, uint32_t priority, bool cached) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count || persist_lock(queue) != 0) return false;
    bool valid = !queue->sealed && atomic_load_explicit(&queue->failure, memory_order_relaxed) == 0 && !queue->nodes[id - 1].configured;
    if (valid) {
        struct persist_node *node = &queue->nodes[id - 1];
        node->configured = true;
        node->priority = priority;
        queue->configured++;
        node->finished = cached;
        if (cached) queue->finished++;
    }
    pthread_mutex_unlock(&queue->mutex);
    return valid;
}

bool squid_persist_node(uint64_t h, uint32_t id, uint32_t priority) {
    return configure_node(h, id, priority, false);
}

bool squid_persist_cached(uint64_t h, uint32_t id) {
    return configure_node(h, id, 0, true);
}

bool squid_persist_edge(uint64_t h, uint32_t consumer, uint32_t producer) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || consumer == 0 || producer == 0 || consumer == producer ||
        consumer > queue->count || producer > queue->count || persist_lock(queue) != 0)
        return false;

    --consumer;
    --producer;
    bool valid = !queue->sealed && atomic_load_explicit(&queue->failure, memory_order_relaxed) == 0 &&
                 queue->nodes[consumer].configured && !queue->nodes[consumer].finished && queue->nodes[producer].configured;
    if (valid && !queue->nodes[producer].finished) {
        uint64_t *words = persist_edges(queue) + producer * queue->edge_words;
        uint64_t bit = UINT64_C(1) << (consumer % 64);
        if ((words[consumer / 64] & bit) == 0) {
            words[consumer / 64] |= bit;
            queue->nodes[consumer].pending++;
            queue->nodes[consumer].full_pending++;
            queue->nodes[producer].consumers++;
        }
    }
    pthread_mutex_unlock(&queue->mutex);
    return valid;
}

static bool persist_worker_exited(pid_t pid, pid_t caller) {
    if (pid == 0 || pid == caller) return false;
    siginfo_t result = {0};
    if (waitid(P_PID, (id_t)pid, &result, WEXITED | WNOHANG | WNOWAIT) == 0)
        return result.si_pid == pid;
    return kill(pid, 0) < 0 && errno == ESRCH;
}

int64_t squid_persist_claim(uint64_t h) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue) return -EINVAL;
    pid_t caller = getpid();
    for (;;) {
        int error = persist_lock(queue);
        if (error != 0) return -error;
        uint64_t now = squid_clock_ns();
        if (!queue->sealed) {
            queue->sealed = true;
            queue->deadline = now + persist_timeout;
            if (queue->count != queue->configured) {
                persist_fail_locked(queue, EINVAL);
            } else {
                queue->ready_len = 0;
                queue->early_len = 0;
                for (uint32_t i = 0; i < queue->count; ++i) {
                    if (!queue->nodes[i].finished && queue->nodes[i].full_pending == 0) persist_heap_push(queue, i);
                }
            }
        }
        int fail = atomic_load_explicit(&queue->failure, memory_order_relaxed);
        if (fail == 0 && queue->finished == queue->count) {
            pthread_mutex_unlock(&queue->mutex);
            return 0;
        }
        if (fail == 0 && now >= queue->deadline) {
            persist_fail_locked(queue, ETIMEDOUT);
            fail = ETIMEDOUT;
        }
        if (fail != 0) {
            error = fail;
            pthread_mutex_unlock(&queue->mutex);
            return -error;
        }

        uint32_t *full_heap = persist_heap(queue);
        uint32_t *early_heap = persist_early_heap(queue);
        while (queue->ready_len != 0 && queue->nodes[full_heap[0]].claimed)
            (void)persist_heap_pop_from(queue, full_heap, &queue->ready_len);
        while (queue->early_len != 0 &&
               (queue->nodes[early_heap[0]].claimed || queue->nodes[early_heap[0]].full_pending == 0))
            (void)persist_heap_pop_from(queue, early_heap, &queue->early_len);

        bool pick_early = false;
        if (queue->early_len != 0) {
            if (queue->ready_len == 0) {
                pick_early = true;
            } else if (persist_higher(queue, early_heap[0], full_heap[0]) &&
                       atomic_load_explicit(&queue->sleeping_waiters, memory_order_relaxed) < queue->max_sleepers) {
                pick_early = true;
            }
        }
        if (pick_early || queue->ready_len != 0) {
            uint32_t best = pick_early
                ? persist_heap_pop_from(queue, early_heap, &queue->early_len)
                : persist_heap_pop_from(queue, full_heap, &queue->ready_len);
            atomic_store_explicit(&queue->ready_approx, queue->ready_len, memory_order_relaxed);
            queue->nodes[best].claimed = true;
            queue->nodes[best].owner = caller;
            queue->active++;
            pthread_mutex_unlock(&queue->mutex);
            return best + 1;
        }
        if (queue->active == 0) {
            persist_fail_locked(queue, EDEADLK);
            pthread_mutex_unlock(&queue->mutex);
            return -EDEADLK;
        }
        for (uint32_t i = 0; i < queue->count; ++i) {
            if (!persist_worker_exited(queue->nodes[i].owner, caller)) continue;
            persist_fail_locked(queue, ECHILD);
            pthread_mutex_unlock(&queue->mutex);
            return -ECHILD;
        }
        uint32_t generation = atomic_load_explicit(&queue->generation, memory_order_relaxed);
        atomic_fetch_add_explicit(&queue->waiters, 1, memory_order_acq_rel);
        uint64_t remaining = queue->deadline - now;
        if (remaining > PERSIST_WAIT_NS) remaining = PERSIST_WAIT_NS;
        struct timespec wait = { .tv_nsec = (long)remaining };
        pthread_mutex_unlock(&queue->mutex);
        (void)syscall(SYS_futex, &queue->generation, FUTEX_WAIT, generation, &wait, NULL, 0);
        atomic_fetch_sub_explicit(&queue->waiters, 1, memory_order_release);
    }
}

static bool persist_valid_packet(const struct persist_queue *queue, uint32_t id, uint32_t kind) {
    return queue && id != 0 && id <= queue->count && kind != 0 && kind <= 3;
}

/* Only pay to construct a declaration packet when it can unblock work.
 * This is a scheduling hint. Readiness is checked again by publish. */
bool squid_persist_blocking(uint64_t h, uint32_t id) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, 3) || persist_lock(queue) != 0) return false;
    bool blocked = false;
    const uint64_t *words = persist_edges(queue) + (id - 1) * queue->edge_words;
    for (uint32_t w = 0; w < queue->edge_words && !blocked; ++w) {
        for (uint64_t bits = words[w]; bits != 0; bits &= bits - 1) {
            uint32_t consumer = w * 64 + (uint32_t)__builtin_ctzll(bits);
            if (queue->nodes[consumer].pending == 1) {
                blocked = true;
                break;
            }
        }
    }
    pthread_mutex_unlock(&queue->mutex);
    return blocked;
}

bool squid_persist_publish(uint64_t h, uint32_t id, uint32_t kind,
                          const uint8_t *bytes, uint64_t len) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, kind) || !bytes || len == 0 ||
        persist_lock(queue) != 0)
        return false;
    struct persist_node *node = &queue->nodes[id - 1];
    struct persist_packet *packet = &node->packets[kind - 1];
    uint32_t seq = atomic_load_explicit(&node->batch_count, memory_order_relaxed);
    bool valid = atomic_load_explicit(&queue->failure, memory_order_relaxed) == 0 &&
                 node->owner == getpid() &&
                 (kind == 3
                      ? (!node->packets[0].length && seq < PERSIST_MAX_BATCHES)
                      : (packet->length == 0 &&
                         (kind != 2 || node->consumers == 0 ||
                          atomic_load_explicit(&node->packets[0].ready, memory_order_relaxed))));
    if (valid && len > PERSIST_ARENA_CAPACITY - queue->arena_used) {
        persist_fail_locked(queue, ENOSPC);
        valid = false;
    }
    if (!valid) {
        pthread_mutex_unlock(&queue->mutex);
        return false;
    }
    uint64_t offset = queue->arena_used;
    if (kind == 3) {
        node->batches[seq].offset = offset;
        node->batches[seq].length = len;
    } else {
        packet->offset = offset;
        packet->length = len;
    }
    queue->arena_used += len;
    pthread_mutex_unlock(&queue->mutex);

    /* Readers only see ready==true / batch_count>seq after arena bytes are committed. */
    memcpy(persist_arena(queue) + offset, bytes, (size_t)len);

    if (persist_lock(queue) != 0) return false;
    if (atomic_load_explicit(&queue->failure, memory_order_relaxed) != 0) {
        pthread_mutex_unlock(&queue->mutex);
        return false;
    }
    if (kind == 3) {
        atomic_store_explicit(&node->batches[seq].ready, true, memory_order_release);
        node->packets[2].offset = offset;
        node->packets[2].length = len;
        atomic_store_explicit(&node->packets[2].ready, true, memory_order_release);
        atomic_store_explicit(&node->batch_count, seq + 1, memory_order_release);
        atomic_store_explicit(&node->wanted_binding, 0, memory_order_release);
        if (seq == 0) {
            const uint64_t *words = persist_edges(queue) + (id - 1) * queue->edge_words;
            for (uint32_t w = 0; w < queue->edge_words; ++w) {
                for (uint64_t bits = words[w]; bits != 0; bits &= bits - 1) {
                    uint32_t consumer = w * 64 + (uint32_t)__builtin_ctzll(bits);
                    if (--queue->nodes[consumer].pending == 0 &&
                        queue->nodes[consumer].full_pending > 0 &&
                        !queue->nodes[consumer].claimed) {
                        persist_early_push(queue, consumer);
                    }
                }
            }
        }
    } else {
        atomic_store_explicit(&packet->ready, true, memory_order_release);
        if (kind == 1) {
            bool had_batch = atomic_load_explicit(&node->batch_count, memory_order_relaxed) > 0;
            atomic_store_explicit(&node->wanted_binding, 0, memory_order_release);
            const uint64_t *words = persist_edges(queue) + (id - 1) * queue->edge_words;
            for (uint32_t w = 0; w < queue->edge_words; ++w) {
                for (uint64_t bits = words[w]; bits != 0; bits &= bits - 1) {
                    uint32_t consumer = w * 64 + (uint32_t)__builtin_ctzll(bits);
                    if (!had_batch && --queue->nodes[consumer].pending == 0 &&
                        queue->nodes[consumer].full_pending > 1 &&
                        !queue->nodes[consumer].claimed) {
                        persist_early_push(queue, consumer);
                    }
                    if (--queue->nodes[consumer].full_pending == 0 &&
                        !queue->nodes[consumer].claimed) {
                        persist_heap_push(queue, consumer);
                    }
                }
            }
        } else if (kind == 2) {
            node->owner = 0;
            node->finished = true;
            queue->active--;
            queue->finished++;
            persist_core_queue(queue)[queue->core_tail++] = id;
        }
    }
    persist_notify(queue);
    pthread_mutex_unlock(&queue->mutex);
    return true;
}

int64_t squid_persist_size(uint64_t h, uint32_t id, uint32_t kind) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, kind)) return -EINVAL;
    const struct persist_packet *packet = &queue->nodes[id - 1].packets[kind - 1];
    bool ready = atomic_load_explicit(&packet->ready, memory_order_acquire);
    int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
    if (fail != 0) return -fail;
    return ready ? (int64_t)packet->length : 0;
}

static int64_t persist_wait_packet(uint64_t h, uint32_t id, uint32_t kind) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, kind)) return -EINVAL;
    const uint64_t started = squid_clock_ns();
    const uint64_t startup_deadline = started + persist_timeout;
    const pid_t caller = getpid();
    uint64_t next_health_check = started + PERSIST_WAIT_NS;
    for (;;) {
        int64_t size = squid_persist_size(h, id, kind);
        if (size != 0) return size;
        int error = persist_lock(queue);
        if (error != 0) return -error;
        size = squid_persist_size(h, id, kind);
        if (size != 0) {
            pthread_mutex_unlock(&queue->mutex);
            return size;
        }
        const uint64_t now = squid_clock_ns();
        const uint64_t deadline = queue->sealed ? queue->deadline : startup_deadline;
        if (now >= deadline) {
            persist_fail_locked(queue, ETIMEDOUT);
            pthread_mutex_unlock(&queue->mutex);
            return -ETIMEDOUT;
        }
        if (now >= next_health_check) {
            for (uint32_t i = 0; i < queue->count; ++i) {
                if (!persist_worker_exited(queue->nodes[i].owner, caller)) continue;
                persist_fail_locked(queue, ECHILD);
                pthread_mutex_unlock(&queue->mutex);
                return -ECHILD;
            }
            next_health_check = now + PERSIST_WAIT_NS;
        }
        const uint32_t generation = atomic_load_explicit(&queue->generation, memory_order_relaxed);
        atomic_fetch_add_explicit(&queue->waiters, 1, memory_order_acq_rel);
        if (kind == 1) atomic_fetch_add_explicit(&queue->sleeping_waiters, 1, memory_order_acq_rel);
        uint64_t remaining = deadline - now;
        if (remaining > PERSIST_WAIT_NS) remaining = PERSIST_WAIT_NS;
        struct timespec wait = { .tv_nsec = (long)remaining };
        pthread_mutex_unlock(&queue->mutex);
        (void)syscall(SYS_futex, &queue->generation, FUTEX_WAIT, generation, &wait, NULL, 0);
        if (kind == 1) atomic_fetch_sub_explicit(&queue->sleeping_waiters, 1, memory_order_release);
        atomic_fetch_sub_explicit(&queue->waiters, 1, memory_order_release);
    }
}

uint32_t squid_persist_batch_seq(uint64_t h, uint32_t id) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count) return 0;
    return atomic_load_explicit(&queue->nodes[id - 1].batch_count, memory_order_acquire);
}

int64_t squid_persist_batch_size(uint64_t h, uint32_t id, uint32_t seq) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count || seq == 0 || seq > PERSIST_MAX_BATCHES) return -EINVAL;
    uint32_t count = atomic_load_explicit(&queue->nodes[id - 1].batch_count, memory_order_acquire);
    int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
    if (fail != 0) return -fail;
    if (seq > count) return 0;
    return (int64_t)queue->nodes[id - 1].batches[seq - 1].length;
}

bool squid_persist_read_batch(uint64_t h, uint32_t id, uint32_t seq, uint8_t *bytes, uint64_t len) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count || seq == 0 || seq > PERSIST_MAX_BATCHES || !bytes || len == 0)
        return false;
    uint32_t count = atomic_load_explicit(&queue->nodes[id - 1].batch_count, memory_order_acquire);
    int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
    if (fail != 0 || seq > count) return false;
    const struct persist_packet *packet = &queue->nodes[id - 1].batches[seq - 1];
    if (packet->length != len) return false;
    memcpy(bytes, persist_arena(queue) + packet->offset, (size_t)len);
    return true;
}

uint32_t squid_persist_wanted_binding(uint64_t h, uint32_t id) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count) return 0;
    return atomic_load_explicit(&queue->nodes[id - 1].wanted_binding, memory_order_relaxed);
}

/* Wait until producer id publishes either its final interface (returns 0) or a
 * declaration batch strictly newer than seen_seq (returns new seq > 0).
 * Returns negative -errno on failure. */
int64_t squid_persist_wait_batch(uint64_t h, uint32_t id, uint32_t seen_seq, uint32_t wanted_binding) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count) return -EINVAL;
    struct persist_node *node = &queue->nodes[id - 1];
    const uint64_t started = squid_clock_ns();
    const uint64_t startup_deadline = started + persist_timeout;
    const pid_t caller = getpid();
    uint64_t next_health_check = started + PERSIST_WAIT_NS;
    for (;;) {
        int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
        if (fail != 0) return -fail;
        if (atomic_load_explicit(&node->packets[0].ready, memory_order_acquire)) return 0;
        uint32_t cur_seq = atomic_load_explicit(&node->batch_count, memory_order_acquire);
        if (cur_seq > seen_seq) return (int64_t)cur_seq;

        int error = persist_lock(queue);
        if (error != 0) return -error;
        fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
        if (fail != 0) {
            pthread_mutex_unlock(&queue->mutex);
            return -fail;
        }
        if (atomic_load_explicit(&node->packets[0].ready, memory_order_acquire)) {
            pthread_mutex_unlock(&queue->mutex);
            return 0;
        }
        cur_seq = atomic_load_explicit(&node->batch_count, memory_order_acquire);
        if (cur_seq > seen_seq) {
            pthread_mutex_unlock(&queue->mutex);
            return (int64_t)cur_seq;
        }
        const uint64_t now = squid_clock_ns();
        const uint64_t deadline = queue->sealed ? queue->deadline : startup_deadline;
        if (now >= deadline) {
            persist_fail_locked(queue, ETIMEDOUT);
            pthread_mutex_unlock(&queue->mutex);
            return -ETIMEDOUT;
        }
        if (now >= next_health_check) {
            for (uint32_t i = 0; i < queue->count; ++i) {
                if (!persist_worker_exited(queue->nodes[i].owner, caller)) continue;
                persist_fail_locked(queue, ECHILD);
                pthread_mutex_unlock(&queue->mutex);
                return -ECHILD;
            }
            next_health_check = now + PERSIST_WAIT_NS;
        }
        if (wanted_binding != 0) {
            uint32_t cur = atomic_load_explicit(&node->wanted_binding, memory_order_relaxed);
            uint32_t next = (cur == 0 || cur == wanted_binding) ? wanted_binding : 0xffffffffu;
            atomic_store_explicit(&node->wanted_binding, next, memory_order_release);
        }
        const uint32_t generation = atomic_load_explicit(&queue->generation, memory_order_relaxed);
        atomic_fetch_add_explicit(&queue->waiters, 1, memory_order_acq_rel);
        atomic_fetch_add_explicit(&queue->sleeping_waiters, 1, memory_order_acq_rel);
        uint64_t remaining = deadline - now;
        if (remaining > PERSIST_WAIT_NS) remaining = PERSIST_WAIT_NS;
        struct timespec wait = { .tv_nsec = (long)remaining };
        pthread_mutex_unlock(&queue->mutex);
        (void)syscall(SYS_futex, &queue->generation, FUTEX_WAIT, generation, &wait, NULL, 0);
        atomic_fetch_sub_explicit(&queue->sleeping_waiters, 1, memory_order_release);
        atomic_fetch_sub_explicit(&queue->waiters, 1, memory_order_release);
    }
}

int64_t squid_persist_wait_core(uint64_t h, uint32_t id) {
    return persist_wait_packet(h, id, 2);
}

int64_t squid_persist_wait_interface(uint64_t h, uint32_t id) {
    return persist_wait_packet(h, id, 1);
}

/* Pops the next completed Core unit in completion order so the coordinator can
 * overlap decoding with worker execution. Returns packet length (> 0) and sets
 * *out_id, 0 when all count units have been popped, or negative -errno on error. */
int64_t squid_persist_wait_any_core(uint64_t h, uint32_t *out_id) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || !out_id) return -EINVAL;
    const uint64_t started = squid_clock_ns();
    const uint64_t startup_deadline = started + persist_timeout;
    const pid_t caller = getpid();
    uint64_t next_health_check = started + PERSIST_WAIT_NS;
    for (;;) {
        int error = persist_lock(queue);
        if (error != 0) return -error;
        int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
        if (fail != 0) {
            pthread_mutex_unlock(&queue->mutex);
            return -fail;
        }
        if (queue->core_head < queue->core_tail) {
            uint32_t id = persist_core_queue(queue)[queue->core_head++];
            int64_t size = (int64_t)queue->nodes[id - 1].packets[1].length;
            pthread_mutex_unlock(&queue->mutex);
            *out_id = id;
            return size;
        }
        if (queue->core_head >= queue->count) {
            pthread_mutex_unlock(&queue->mutex);
            *out_id = 0;
            return 0;
        }
        const uint64_t now = squid_clock_ns();
        const uint64_t deadline = queue->sealed ? queue->deadline : startup_deadline;
        if (now >= deadline) {
            persist_fail_locked(queue, ETIMEDOUT);
            pthread_mutex_unlock(&queue->mutex);
            return -ETIMEDOUT;
        }
        if (now >= next_health_check) {
            for (uint32_t i = 0; i < queue->count; ++i) {
                if (!persist_worker_exited(queue->nodes[i].owner, caller)) continue;
                persist_fail_locked(queue, ECHILD);
                pthread_mutex_unlock(&queue->mutex);
                return -ECHILD;
            }
            next_health_check = now + PERSIST_WAIT_NS;
        }
        const uint32_t generation = atomic_load_explicit(&queue->generation, memory_order_relaxed);
        atomic_fetch_add_explicit(&queue->waiters, 1, memory_order_acq_rel);
        uint64_t remaining = deadline - now;
        if (remaining > PERSIST_WAIT_NS) remaining = PERSIST_WAIT_NS;
        struct timespec wait = { .tv_nsec = (long)remaining };
        pthread_mutex_unlock(&queue->mutex);
        (void)syscall(SYS_futex, &queue->generation, FUTEX_WAIT, generation, &wait, NULL, 0);
        atomic_fetch_sub_explicit(&queue->waiters, 1, memory_order_release);
    }
}

bool squid_persist_read(uint64_t h, uint32_t id, uint32_t kind, uint8_t *bytes, uint64_t len) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, kind) || !bytes || len == 0) return false;
    const struct persist_packet *packet = &queue->nodes[id - 1].packets[kind - 1];
    bool ready = atomic_load_explicit(&packet->ready, memory_order_acquire);
    int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
    if (fail != 0 || !ready || packet->length != len) return false;
    memcpy(bytes, persist_arena(queue) + packet->offset, (size_t)len);
    return true;
}

bool squid_persist_read_at(uint64_t h, uint32_t id, uint32_t kind,
                          uint64_t byte_offset, const uint8_t *bytes, uint64_t len) {
    struct persist_queue *queue = persist_queue(h);
    if (!persist_valid_packet(queue, id, kind) || (!bytes && len != 0)) return false;
    const struct persist_packet *packet = &queue->nodes[id - 1].packets[kind - 1];
    bool ready = atomic_load_explicit(&packet->ready, memory_order_acquire);
    int fail = atomic_load_explicit(&queue->failure, memory_order_acquire);
    if (fail != 0 || !ready || byte_offset > packet->length || len > packet->length - byte_offset)
        return false;
    if (len != 0) memcpy((void *)bytes, persist_arena(queue) + packet->offset + byte_offset, (size_t)len);
    return true;
}

uint32_t squid_persist_consumers(uint64_t h, uint32_t id) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || id == 0 || id > queue->count) return 0;
    return queue->nodes[id - 1].consumers;
}

void squid_persist_fail(uint64_t h) {
    struct persist_queue *queue = persist_queue(h);
    if (!queue || persist_lock(queue) != 0) return;
    persist_fail_locked(queue, ECANCELED);
    pthread_mutex_unlock(&queue->mutex);
}

void squid_persist_retain(uint64_t h) {
    struct persist_queue *queue = persist_queue(h);
    if (queue) atomic_fetch_add_explicit(&queue->refs, 1, memory_order_relaxed);
}

void squid_persist_close(uint64_t h) {
    struct persist_queue *queue = persist_queue(h);
    if (queue && atomic_fetch_sub_explicit(&queue->refs, 1, memory_order_acq_rel) == 1)
        munmap(queue, queue->map_length);
}

/* Persistent lock-free shared-memory streaming pool for parallel Wasm emission.
 * Forked once per emitAll; the parent appends incremental delta sync chunks and
 * job descriptors while workers continuously claim jobs with a lock-free CAS
 * loop (zero global wave barriers). The parent commits replies in exact FIFO
 * queue order as soon as each slot completes. */
enum {
    EMIT_POOL_MAX_WORKERS = 16,
    EMIT_POOL_MAX_JOBS = 65536,
    EMIT_POOL_MAX_CHUNKS = 1024,
    EMIT_POOL_SYNC_CAP = 64 * 1024 * 1024,
    EMIT_POOL_LANE_CAP = 64 * 1024 * 1024,
};
struct emit_job_reply {
    uint32_t lane;
    uint32_t offset;
    _Atomic uint32_t size_plus_one;
};
struct emit_sync_chunk {
    uint64_t offset;
    uint32_t length;
    uint32_t reserved;
};
struct emit_job_spec {
    uint32_t q_slot;
    uint32_t parent_inst;
    uint32_t min_chunks;
};
struct emit_pool {
    _Atomic uint32_t chunk_count;
    _Atomic uint32_t total_jobs;
    _Atomic uint32_t next_job;
    _Atomic uint32_t wake_seq;
    _Atomic uint32_t sleeping_workers;
    _Atomic uint32_t stopped;
    _Atomic uint32_t failed;
    _Atomic uint32_t waiting_slot;
    _Atomic pid_t worker_pids[EMIT_POOL_MAX_WORKERS];
    struct emit_sync_chunk chunks[EMIT_POOL_MAX_CHUNKS];
    struct emit_job_spec jobs[EMIT_POOL_MAX_JOBS];
    struct emit_job_reply replies[EMIT_POOL_MAX_JOBS];
    pid_t parent_pid;
    uint32_t worker_count;
    uint64_t deadline;
    uint64_t sync_used;
    uint64_t lane_used[EMIT_POOL_MAX_WORKERS];
    size_t map_length;
};
static struct emit_pool *emit_pool_ptr(uint64_t h) {
    return (struct emit_pool *)(uintptr_t)h;
}
static size_t emit_pool_header_size(void) {
    size_t s = sizeof(struct emit_pool);
    return (s + 4095) & ~(size_t)4095;
}
static uint8_t *emit_pool_sync_buf(struct emit_pool *p) {
    return (uint8_t *)p + emit_pool_header_size();
}
static uint8_t *emit_pool_lane_buf(struct emit_pool *p, uint32_t lane) {
    return emit_pool_sync_buf(p) + (size_t)EMIT_POOL_SYNC_CAP +
           (size_t)lane * (size_t)EMIT_POOL_LANE_CAP;
}
uint64_t squid_emit_pool_open(uint32_t workers) {
    if (workers == 0 || workers > EMIT_POOL_MAX_WORKERS) return 0;
    size_t map_len = emit_pool_header_size() + (size_t)EMIT_POOL_SYNC_CAP +
                     (size_t)workers * (size_t)EMIT_POOL_LANE_CAP;
    struct emit_pool *p = mmap(NULL, map_len, PROT_READ | PROT_WRITE,
                               MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return 0;
    atomic_init(&p->chunk_count, 0);
    atomic_init(&p->total_jobs, 0);
    atomic_init(&p->next_job, 0);
    atomic_init(&p->wake_seq, 0);
    atomic_init(&p->sleeping_workers, 0);
    atomic_init(&p->stopped, 0);
    atomic_init(&p->failed, 0);
    atomic_init(&p->waiting_slot, UINT32_MAX);
    for (uint32_t i = 0; i < EMIT_POOL_MAX_WORKERS; ++i) {
        atomic_init(&p->worker_pids[i], 0);
        p->lane_used[i] = 0;
    }
    p->parent_pid = getpid();
    p->worker_count = workers;
    p->deadline = squid_clock_ns() + persist_timeout;
    p->sync_used = 0;
    p->map_length = map_len;
    return (uint64_t)(uintptr_t)p;
}
void squid_emit_pool_close(uint64_t h) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (p) munmap(p, p->map_length);
}
void squid_emit_pool_register(uint64_t h, uint32_t lane) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || lane >= EMIT_POOL_MAX_WORKERS) return;
    atomic_store_explicit(&p->worker_pids[lane], getpid(), memory_order_release);
}
void squid_emit_pool_stop(uint64_t h) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p) return;
    atomic_store_explicit(&p->stopped, 1, memory_order_release);
    atomic_fetch_add_explicit(&p->wake_seq, 1, memory_order_seq_cst);
    (void)syscall(SYS_futex, &p->wake_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
}
bool squid_emit_pool_push_chunk(uint64_t h, const uint8_t *sync_bytes, uint64_t sync_len,
                                const uint32_t *q_slots, const uint32_t *p_insts,
                                uint32_t job_count) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || job_count == 0) return false;
    uint32_t cidx = atomic_load_explicit(&p->chunk_count, memory_order_relaxed);
    uint32_t old_total = atomic_load_explicit(&p->total_jobs, memory_order_relaxed);
    if (cidx >= EMIT_POOL_MAX_CHUNKS || old_total > EMIT_POOL_MAX_JOBS ||
        job_count > EMIT_POOL_MAX_JOBS - old_total ||
        sync_len > EMIT_POOL_SYNC_CAP - p->sync_used) {
        return false;
    }
    for (uint32_t i = 0; i < job_count; ++i) {
        if (q_slots[i] >= EMIT_POOL_MAX_JOBS) return false;
    }
    if (sync_len != 0) memcpy(emit_pool_sync_buf(p) + p->sync_used, sync_bytes, (size_t)sync_len);
    p->chunks[cidx].offset = p->sync_used;
    p->chunks[cidx].length = (uint32_t)sync_len;
    p->chunks[cidx].reserved = 0;
    p->sync_used += sync_len;
    const uint32_t new_chunks = cidx + 1;
    for (uint32_t i = 0; i < job_count; ++i) {
        uint32_t q_slot = q_slots[i];
        atomic_store_explicit(&p->replies[q_slot].size_plus_one, 0, memory_order_relaxed);
        p->jobs[old_total + i].q_slot = q_slot;
        p->jobs[old_total + i].parent_inst = p_insts[i];
        p->jobs[old_total + i].min_chunks = new_chunks;
    }
    p->deadline = squid_clock_ns() + persist_timeout;
    atomic_store_explicit(&p->chunk_count, new_chunks, memory_order_release);
    atomic_store_explicit(&p->total_jobs, old_total + job_count, memory_order_release);
    atomic_fetch_add_explicit(&p->wake_seq, 1, memory_order_seq_cst);
    if (atomic_load_explicit(&p->sleeping_workers, memory_order_seq_cst) > 0)
        (void)syscall(SYS_futex, &p->wake_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
    return true;
}
uint32_t squid_emit_pool_backlog(uint64_t h) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p) return 0;
    uint32_t total = atomic_load_explicit(&p->total_jobs, memory_order_relaxed);
    uint32_t next = atomic_load_explicit(&p->next_job, memory_order_relaxed);
    return total > next ? (total - next) : 0;
}
bool squid_emit_pool_job_ready(uint64_t h, uint32_t q_slot) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || q_slot >= EMIT_POOL_MAX_JOBS) return false;
    return atomic_load_explicit(&p->replies[q_slot].size_plus_one, memory_order_acquire) != 0;
}
int64_t squid_emit_pool_claim_stream(uint64_t h, uint32_t *out_q_slot,
                                     uint32_t *out_p_inst, uint32_t *out_chunk_count) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p) return -1;
    for (;;) {
        uint32_t seq = atomic_load_explicit(&p->wake_seq, memory_order_acquire);
        if (atomic_load_explicit(&p->stopped, memory_order_acquire) != 0 ||
            atomic_load_explicit(&p->failed, memory_order_acquire) != 0)
            return -1;
        uint32_t total = atomic_load_explicit(&p->total_jobs, memory_order_acquire);
        uint32_t cur = atomic_load_explicit(&p->next_job, memory_order_relaxed);
        while (cur < total) {
            if (atomic_compare_exchange_weak_explicit(
                    &p->next_job, &cur, cur + 1,
                    memory_order_acq_rel, memory_order_relaxed)) {
                *out_q_slot = p->jobs[cur].q_slot;
                *out_p_inst = p->jobs[cur].parent_inst;
                uint32_t cc = atomic_load_explicit(&p->chunk_count, memory_order_acquire);
                if (cc < p->jobs[cur].min_chunks) cc = p->jobs[cur].min_chunks;
                *out_chunk_count = cc;
                return (int64_t)cur;
            }
        }
        if (p->parent_pid > 1 && kill(p->parent_pid, 0) < 0 && errno == ESRCH) return -1;
        atomic_fetch_add_explicit(&p->sleeping_workers, 1, memory_order_seq_cst);
        if (atomic_load_explicit(&p->wake_seq, memory_order_seq_cst) == seq &&
            atomic_load_explicit(&p->stopped, memory_order_acquire) == 0 &&
            atomic_load_explicit(&p->failed, memory_order_acquire) == 0) {
            struct timespec wait = { .tv_nsec = PERSIST_WAIT_NS };
            (void)syscall(SYS_futex, &p->wake_seq, FUTEX_WAIT, seq, &wait, NULL, 0);
        }
        atomic_fetch_sub_explicit(&p->sleeping_workers, 1, memory_order_release);
    }
}
uint64_t squid_emit_pool_chunk_len(uint64_t h, uint32_t chunk_idx) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || chunk_idx >= EMIT_POOL_MAX_CHUNKS) return 0;
    if (chunk_idx >= atomic_load_explicit(&p->chunk_count, memory_order_acquire)) return 0;
    return p->chunks[chunk_idx].length;
}
bool squid_emit_pool_chunk_read(uint64_t h, uint32_t chunk_idx, uint8_t *out, uint64_t len) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || chunk_idx >= EMIT_POOL_MAX_CHUNKS) return false;
    if (chunk_idx >= atomic_load_explicit(&p->chunk_count, memory_order_acquire)) return false;
    const struct emit_sync_chunk *c = &p->chunks[chunk_idx];
    if (len != c->length || c->offset > EMIT_POOL_SYNC_CAP || len > EMIT_POOL_SYNC_CAP - c->offset)
        return false;
    if (len != 0) memcpy(out, emit_pool_sync_buf(p) + c->offset, (size_t)len);
    return true;
}
void squid_emit_pool_publish_job(uint64_t h, uint32_t lane, uint32_t q_slot,
                                const uint8_t *pkt, uint64_t len) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || lane >= p->worker_count || q_slot >= EMIT_POOL_MAX_JOBS) return;
    const uint64_t used = p->lane_used[lane];
    if (len > EMIT_POOL_LANE_CAP - used) len = 0;
    if (len != 0) memcpy(emit_pool_lane_buf(p, lane) + used, pkt, (size_t)len);
    p->lane_used[lane] = used + len;
    struct emit_job_reply *reply = &p->replies[q_slot];
    reply->lane = lane;
    reply->offset = (uint32_t)used;
    atomic_store_explicit(&reply->size_plus_one, (uint32_t)len + 1, memory_order_seq_cst);
    if (atomic_load_explicit(&p->waiting_slot, memory_order_seq_cst) == q_slot)
        (void)syscall(SYS_futex, &reply->size_plus_one, FUTEX_WAKE, 1, NULL, NULL, 0);
}
int64_t squid_emit_pool_wait_job(uint64_t h, uint32_t q_slot, const uint32_t *pids, uint32_t count) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || q_slot >= EMIT_POOL_MAX_JOBS) return -1;
    struct emit_job_reply *reply = &p->replies[q_slot];
    uint32_t size = atomic_load_explicit(&reply->size_plus_one, memory_order_acquire);
    if (size != 0) return (int64_t)size - 1;
    atomic_store_explicit(&p->waiting_slot, q_slot, memory_order_seq_cst);
    const pid_t caller = getpid();
    const uint64_t deadline = p->deadline;
    uint64_t next_health_check = squid_clock_ns() + PERSIST_WAIT_NS;
    while ((size = atomic_load_explicit(&reply->size_plus_one, memory_order_seq_cst)) == 0) {
        if (atomic_load_explicit(&p->failed, memory_order_acquire) != 0) break;
        const uint64_t now = squid_clock_ns();
        if (now >= deadline) break;
        if (now >= next_health_check) {
            for (uint32_t i = 0; i < count; ++i) {
                if (pids[i] && persist_worker_exited((pid_t)pids[i], caller)) {
                    atomic_store_explicit(&p->failed, 1, memory_order_release);
                    atomic_store_explicit(&p->waiting_slot, UINT32_MAX, memory_order_release);
                    return -1;
                }
            }
            for (uint32_t i = 0; i < p->worker_count; ++i) {
                pid_t wpid = atomic_load_explicit(&p->worker_pids[i], memory_order_acquire);
                if (wpid > 0 && persist_worker_exited(wpid, caller)) {
                    atomic_store_explicit(&p->failed, 1, memory_order_release);
                    atomic_store_explicit(&p->waiting_slot, UINT32_MAX, memory_order_release);
                    return -1;
                }
            }
            next_health_check = now + PERSIST_WAIT_NS;
        }
        struct timespec wait = { .tv_nsec = PERSIST_WAIT_NS };
        (void)syscall(SYS_futex, &reply->size_plus_one, FUTEX_WAIT, 0, &wait, NULL, 0);
    }
    atomic_store_explicit(&p->waiting_slot, UINT32_MAX, memory_order_release);
    return size == 0 ? -1 : (int64_t)size - 1;
}
bool squid_emit_pool_read_job(uint64_t h, uint32_t q_slot, uint8_t *out, uint64_t len) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p || q_slot >= EMIT_POOL_MAX_JOBS) return false;
    const struct emit_job_reply *reply = &p->replies[q_slot];
    uint32_t size = atomic_load_explicit(&reply->size_plus_one, memory_order_acquire);
    if (size == 0 || len != size - 1 || reply->lane >= p->worker_count ||
        reply->offset > EMIT_POOL_LANE_CAP || len > EMIT_POOL_LANE_CAP - reply->offset) return false;
    memcpy(out, emit_pool_lane_buf(p, reply->lane) + reply->offset, (size_t)len);
    return true;
}
void squid_emit_pool_worker_fail(uint64_t h) {
    struct emit_pool *p = emit_pool_ptr(h);
    if (!p) return;
    atomic_store_explicit(&p->failed, 1, memory_order_release);
    atomic_fetch_add_explicit(&p->wake_seq, 1, memory_order_seq_cst);
    (void)syscall(SYS_futex, &p->wake_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
    uint32_t slot = atomic_load_explicit(&p->waiting_slot, memory_order_seq_cst);
    if (slot < EMIT_POOL_MAX_JOBS)
        (void)syscall(SYS_futex, &p->replies[slot].size_plus_one, FUTEX_WAKE, 1, NULL, NULL, 0);
}

/* Persistent multi-wave shared-memory pool for post-emit Wasm cleanup passes.
 * Forked once per cleanup stage (Half 1 / Half 2) so workers keep their own
 * sharded decoded-body caches across passes with zero inter-pass forks.
 * Parent broadcasts compact pass metadata, runs lane 0, waits on one futex
 * barrier per wave, and commits replies in exact function-index order. */
enum {
    CSTAGE_MAX_WORKERS = 16,
    CSTAGE_MAX_ITEMS = 1 << 22,
    CSTAGE_META_CAP = 32 * 1024 * 1024,
    CSTAGE_LANE_CAP = 64 * 1024 * 1024,
};
struct cstage_slot {
    uint32_t lane;
    uint32_t offset;
    uint32_t length;
    uint32_t flags;
};
struct cstage_pool {
    _Atomic uint32_t wave_seq;
    _Atomic uint32_t done_count;
    _Atomic uint32_t sleeping_workers;
    _Atomic uint32_t stopped;
    _Atomic uint32_t failed;
    _Atomic pid_t worker_pids[CSTAGE_MAX_WORKERS];
    pid_t parent_pid;
    uint32_t worker_count;
    uint32_t max_items;
    uint32_t item_count;
    uint32_t wave_kind;
    uint32_t wave_arg;
    uint64_t meta_len;
    size_t slots_offset;
    size_t meta_offset;
    size_t bufs_offset;
    size_t map_length;
    uint64_t lane_used[CSTAGE_MAX_WORKERS];
};
static struct cstage_pool *cstage_ptr(uint64_t h) {
    return (struct cstage_pool *)(uintptr_t)h;
}
static struct cstage_slot *cstage_slots(struct cstage_pool *p) {
    return (struct cstage_slot *)((uint8_t *)p + p->slots_offset);
}
static uint8_t *cstage_meta_buf(struct cstage_pool *p) {
    return (uint8_t *)p + p->meta_offset;
}
static uint8_t *cstage_lane_buf(struct cstage_pool *p, uint32_t lane) {
    return (uint8_t *)p + p->bufs_offset + (size_t)lane * (size_t)CSTAGE_LANE_CAP;
}
uint64_t squid_cstage_open(uint32_t workers, uint32_t max_items) {
    if (workers < 2 || workers > CSTAGE_MAX_WORKERS ||
        max_items == 0 || max_items > CSTAGE_MAX_ITEMS) return 0;
    size_t slots_off = (sizeof(struct cstage_pool) + 15) & ~(size_t)15;
    size_t slots_bytes = (size_t)max_items * sizeof(struct cstage_slot);
    size_t meta_off = (slots_off + slots_bytes + 4095) & ~(size_t)4095;
    size_t bufs_off = meta_off + (size_t)CSTAGE_META_CAP;
    size_t map_len = bufs_off + (size_t)workers * (size_t)CSTAGE_LANE_CAP;
    struct cstage_pool *p = mmap(NULL, map_len, PROT_READ | PROT_WRITE,
                                 MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return 0;
    atomic_init(&p->wave_seq, 0);
    atomic_init(&p->done_count, 0);
    atomic_init(&p->sleeping_workers, 0);
    atomic_init(&p->stopped, 0);
    atomic_init(&p->failed, 0);
    for (uint32_t i = 0; i < CSTAGE_MAX_WORKERS; ++i) atomic_init(&p->worker_pids[i], 0);
    p->parent_pid = getpid();
    p->worker_count = workers;
    p->max_items = max_items;
    p->slots_offset = slots_off;
    p->meta_offset = meta_off;
    p->bufs_offset = bufs_off;
    p->map_length = map_len;
    return (uint64_t)(uintptr_t)p;
}
void squid_cstage_close(uint64_t h) {
    struct cstage_pool *p = cstage_ptr(h);
    if (p) munmap(p, p->map_length);
}
void squid_cstage_register(uint64_t h, uint32_t lane) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || lane >= CSTAGE_MAX_WORKERS) return;
    atomic_store_explicit(&p->worker_pids[lane], getpid(), memory_order_release);
}
bool squid_cstage_begin_wave(uint64_t h, uint32_t wave_kind, uint32_t wave_arg,
                             uint32_t item_count, const uint8_t *meta, uint64_t meta_len) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || item_count > p->max_items || meta_len > CSTAGE_META_CAP ||
        atomic_load_explicit(&p->failed, memory_order_acquire) != 0) return false;
    if (item_count != 0) memset(cstage_slots(p), 0, (size_t)item_count * sizeof(struct cstage_slot));
    for (uint32_t i = 0; i < p->worker_count; ++i) p->lane_used[i] = 0;
    if (meta_len != 0) memcpy(cstage_meta_buf(p), meta, (size_t)meta_len);
    p->wave_kind = wave_kind;
    p->wave_arg = wave_arg;
    p->item_count = item_count;
    p->meta_len = meta_len;
    atomic_store_explicit(&p->done_count, 0, memory_order_release);
    atomic_fetch_add_explicit(&p->wave_seq, 1, memory_order_seq_cst);
    if (atomic_load_explicit(&p->sleeping_workers, memory_order_seq_cst) > 0)
        (void)syscall(SYS_futex, &p->wave_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
    return true;
}
uint32_t squid_cstage_worker_wait(uint64_t h, uint32_t last_seq, uint32_t *out_kind,
                                  uint32_t *out_arg, uint32_t *out_items, uint64_t *out_meta_len) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p) return 0;
    for (;;) {
        if (atomic_load_explicit(&p->stopped, memory_order_acquire) != 0 ||
            atomic_load_explicit(&p->failed, memory_order_acquire) != 0) return 0;
        uint32_t seq = atomic_load_explicit(&p->wave_seq, memory_order_acquire);
        if (seq != last_seq) {
            *out_kind = p->wave_kind;
            *out_arg = p->wave_arg;
            *out_items = p->item_count;
            *out_meta_len = p->meta_len;
            return seq;
        }
        if (p->parent_pid > 1 && kill(p->parent_pid, 0) < 0 && errno == ESRCH) return 0;
        atomic_fetch_add_explicit(&p->sleeping_workers, 1, memory_order_seq_cst);
        if (atomic_load_explicit(&p->wave_seq, memory_order_seq_cst) == last_seq &&
            atomic_load_explicit(&p->stopped, memory_order_acquire) == 0 &&
            atomic_load_explicit(&p->failed, memory_order_acquire) == 0) {
            struct timespec wait = { .tv_nsec = PERSIST_WAIT_NS };
            (void)syscall(SYS_futex, &p->wave_seq, FUTEX_WAIT, last_seq, &wait, NULL, 0);
        }
        atomic_fetch_sub_explicit(&p->sleeping_workers, 1, memory_order_release);
    }
}
bool squid_cstage_read_meta(uint64_t h, uint8_t *dst, uint64_t len) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || len != p->meta_len || len > CSTAGE_META_CAP) return false;
    if (len != 0) memcpy(dst, cstage_meta_buf(p), (size_t)len);
    return true;
}
bool squid_cstage_put(uint64_t h, uint32_t lane, uint32_t item, uint32_t flags,
                      const uint8_t *bytes, uint64_t len) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || lane >= p->worker_count || item >= p->item_count) {
        if (p) atomic_store_explicit(&p->failed, 1, memory_order_release);
        return false;
    }
    uint64_t used = p->lane_used[lane];
    if (len > (uint64_t)CSTAGE_LANE_CAP - used) {
        atomic_store_explicit(&p->failed, 1, memory_order_release);
        return false;
    }
    if (len != 0) memcpy(cstage_lane_buf(p, lane) + used, bytes, (size_t)len);
    p->lane_used[lane] = used + len;
    struct cstage_slot *slot = &cstage_slots(p)[item];
    slot->lane = lane;
    slot->offset = (uint32_t)used;
    slot->length = (uint32_t)len;
    slot->flags = flags;
    return true;
}
void squid_cstage_worker_done(uint64_t h) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p) return;
    uint32_t prev = atomic_fetch_add_explicit(&p->done_count, 1, memory_order_seq_cst);
    if (prev + 1 >= p->worker_count - 1)
        (void)syscall(SYS_futex, &p->done_count, FUTEX_WAKE, 1, NULL, NULL, 0);
}
bool squid_cstage_wait_wave(uint64_t h, const uint32_t *leader_pids, uint32_t leader_count) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p) return false;
    const uint32_t target = p->worker_count - 1;
    const pid_t caller = getpid();
    uint64_t next_check = squid_clock_ns() + PERSIST_WAIT_NS;
    for (;;) {
        uint32_t d = atomic_load_explicit(&p->done_count, memory_order_acquire);
        if (d >= target) return atomic_load_explicit(&p->failed, memory_order_acquire) == 0;
        if (atomic_load_explicit(&p->failed, memory_order_acquire) != 0) return false;
        uint64_t now = squid_clock_ns();
        if (now >= next_check) {
            for (uint32_t i = 0; i < leader_count; ++i) {
                if (leader_pids[i] && persist_worker_exited((pid_t)leader_pids[i], caller)) {
                    atomic_store_explicit(&p->failed, 1, memory_order_release);
                    return false;
                }
            }
            for (uint32_t i = 1; i < p->worker_count; ++i) {
                pid_t wpid = atomic_load_explicit(&p->worker_pids[i], memory_order_acquire);
                if (wpid > 0 && persist_worker_exited(wpid, caller)) {
                    atomic_store_explicit(&p->failed, 1, memory_order_release);
                    return false;
                }
            }
            next_check = now + PERSIST_WAIT_NS;
        }
        struct timespec wait = { .tv_nsec = PERSIST_WAIT_NS };
        (void)syscall(SYS_futex, &p->done_count, FUTEX_WAIT, d, &wait, NULL, 0);
    }
}
void squid_cstage_stop(uint64_t h) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p) return;
    atomic_store_explicit(&p->stopped, 1, memory_order_release);
    atomic_fetch_add_explicit(&p->wave_seq, 1, memory_order_seq_cst);
    (void)syscall(SYS_futex, &p->wave_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
}
void squid_cstage_fail(uint64_t h) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p) return;
    atomic_store_explicit(&p->failed, 1, memory_order_release);
    atomic_fetch_add_explicit(&p->wave_seq, 1, memory_order_seq_cst);
    (void)syscall(SYS_futex, &p->wave_seq, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
    (void)syscall(SYS_futex, &p->done_count, FUTEX_WAKE, 1, NULL, NULL, 0);
}
uint32_t squid_cstage_get_meta(uint64_t h, uint32_t item, uint32_t *out_flags) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || item >= p->item_count) {
        if (out_flags) *out_flags = 0;
        return 0;
    }
    const struct cstage_slot *slot = &cstage_slots(p)[item];
    if (out_flags) *out_flags = slot->flags;
    return slot->length;
}
bool squid_cstage_read(uint64_t h, uint32_t item, uint8_t *dst, uint64_t len) {
    struct cstage_pool *p = cstage_ptr(h);
    if (!p || item >= p->item_count) return false;
    const struct cstage_slot *slot = &cstage_slots(p)[item];
    if (len != slot->length || slot->lane >= p->worker_count ||
        slot->offset > CSTAGE_LANE_CAP ||
        len > (uint64_t)CSTAGE_LANE_CAP - slot->offset) return false;
    if (len != 0) memcpy(dst, cstage_lane_buf(p, slot->lane) + slot->offset, (size_t)len);
    return true;
}
#else
uint8_t squid_available_workers(void) { return 1; }
void squid_persist_kill_child(uint32_t pid) { (void)pid; }
uint64_t squid_persist_open(uint32_t count) { (void)count; return 0; }
void squid_persist_set_workers(uint64_t h, uint32_t workers) { (void)h; (void)workers; }
bool squid_persist_should_early(uint64_t h, uint32_t id) { (void)h; (void)id; return false; }
uint32_t squid_persist_batch_seq(uint64_t h, uint32_t id) { (void)h; (void)id; return 0; }
int64_t squid_persist_batch_size(uint64_t h, uint32_t id, uint32_t seq) { (void)h; (void)id; (void)seq; return -ENOTSUP; }
bool squid_persist_read_batch(uint64_t h, uint32_t id, uint32_t seq, uint8_t *bytes, uint64_t len) {
    (void)h; (void)id; (void)seq; (void)bytes; (void)len; return false;
}
uint32_t squid_persist_wanted_binding(uint64_t h, uint32_t id) { (void)h; (void)id; return 0; }
int64_t squid_persist_wait_batch(uint64_t h, uint32_t id, uint32_t seen_seq, uint32_t wanted_binding) {
    (void)h; (void)id; (void)seen_seq; (void)wanted_binding; return -ENOTSUP;
}
bool squid_persist_cached(uint64_t h, uint32_t id) { (void)h; (void)id; return false; }
bool squid_persist_node(uint64_t h, uint32_t id, uint32_t priority) {
    (void)h; (void)id; (void)priority; return false;
}
bool squid_persist_edge(uint64_t h, uint32_t consumer, uint32_t producer) {
    (void)h; (void)consumer; (void)producer; return false;
}
int64_t squid_persist_claim(uint64_t h) { (void)h; return -ENOTSUP; }
bool squid_persist_blocking(uint64_t h, uint32_t id) { (void)h; (void)id; return false; }
bool squid_persist_publish(uint64_t h, uint32_t id, uint32_t kind,
                          const uint8_t *bytes, uint64_t len) {
    (void)h; (void)id; (void)kind; (void)bytes; (void)len; return false;
}
int64_t squid_persist_size(uint64_t h, uint32_t id, uint32_t kind) {
    (void)h; (void)id; (void)kind; return -ENOTSUP;
}
int64_t squid_persist_wait_interface(uint64_t h, uint32_t id) {
    (void)h; (void)id; return -ENOTSUP;
}
int64_t squid_persist_wait_core(uint64_t h, uint32_t id) {
    (void)h; (void)id; return -ENOTSUP;
}
int64_t squid_persist_wait_any_core(uint64_t h, uint32_t *out_id) {
    (void)h; (void)out_id; return -ENOTSUP;
}
bool squid_persist_read(uint64_t h, uint32_t id, uint32_t kind,
                       uint8_t *bytes, uint64_t len) {
    (void)h; (void)id; (void)kind; (void)bytes; (void)len; return false;
}
bool squid_persist_read_at(uint64_t h, uint32_t id, uint32_t kind,
                          uint64_t byte_offset, const uint8_t *bytes, uint64_t len) {
    (void)h; (void)id; (void)kind; (void)byte_offset; (void)bytes; (void)len; return false;
}
uint32_t squid_persist_consumers(uint64_t h, uint32_t id) { (void)h; (void)id; return 0; }
void squid_persist_fail(uint64_t h) { (void)h; }
void squid_persist_retain(uint64_t h) { (void)h; }
void squid_persist_close(uint64_t h) { (void)h; }
uint64_t squid_emit_pool_open(uint32_t workers) { (void)workers; return 0; }
void squid_emit_pool_close(uint64_t h) { (void)h; }
void squid_emit_pool_register(uint64_t h, uint32_t lane) { (void)h; (void)lane; }
void squid_emit_pool_stop(uint64_t h) { (void)h; }
bool squid_emit_pool_push_chunk(uint64_t h, const uint8_t *sync_bytes, uint64_t sync_len,
                                const uint32_t *q_slots, const uint32_t *p_insts,
                                uint32_t job_count) {
    (void)h; (void)sync_bytes; (void)sync_len; (void)q_slots; (void)p_insts; (void)job_count; return false;
}
uint32_t squid_emit_pool_backlog(uint64_t h) { (void)h; return 0; }
bool squid_emit_pool_job_ready(uint64_t h, uint32_t q_slot) { (void)h; (void)q_slot; return false; }
int64_t squid_emit_pool_claim_stream(uint64_t h, uint32_t *out_q_slot,
                                     uint32_t *out_p_inst, uint32_t *out_chunk_count) {
    (void)h; (void)out_q_slot; (void)out_p_inst; (void)out_chunk_count; return -1;
}
uint64_t squid_emit_pool_chunk_len(uint64_t h, uint32_t chunk_idx) { (void)h; (void)chunk_idx; return 0; }
bool squid_emit_pool_chunk_read(uint64_t h, uint32_t chunk_idx, uint8_t *out, uint64_t len) {
    (void)h; (void)chunk_idx; (void)out; (void)len; return false;
}
void squid_emit_pool_publish_job(uint64_t h, uint32_t lane, uint32_t q_slot,
                                const uint8_t *pkt, uint64_t len) {
    (void)h; (void)lane; (void)q_slot; (void)pkt; (void)len;
}
int64_t squid_emit_pool_wait_job(uint64_t h, uint32_t q_slot, const uint32_t *pids, uint32_t count) {
    (void)h; (void)q_slot; (void)pids; (void)count; return -1;
}
bool squid_emit_pool_read_job(uint64_t h, uint32_t q_slot, uint8_t *out, uint64_t len) {
    (void)h; (void)q_slot; (void)out; (void)len; return false;
}
void squid_emit_pool_worker_fail(uint64_t h) { (void)h; }
uint64_t squid_cstage_open(uint32_t workers, uint32_t max_items) { (void)workers; (void)max_items; return 0; }
void squid_cstage_close(uint64_t h) { (void)h; }
void squid_cstage_register(uint64_t h, uint32_t lane) { (void)h; (void)lane; }
bool squid_cstage_begin_wave(uint64_t h, uint32_t wave_kind, uint32_t wave_arg,
                             uint32_t item_count, const uint8_t *meta, uint64_t meta_len) {
    (void)h; (void)wave_kind; (void)wave_arg; (void)item_count; (void)meta; (void)meta_len; return false;
}
uint32_t squid_cstage_worker_wait(uint64_t h, uint32_t last_seq, uint32_t *out_kind,
                                  uint32_t *out_arg, uint32_t *out_items, uint64_t *out_meta_len) {
    (void)h; (void)last_seq; (void)out_kind; (void)out_arg; (void)out_items; (void)out_meta_len; return 0;
}
bool squid_cstage_read_meta(uint64_t h, uint8_t *dst, uint64_t len) { (void)h; (void)dst; (void)len; return false; }
bool squid_cstage_put(uint64_t h, uint32_t lane, uint32_t item, uint32_t flags,
                      const uint8_t *bytes, uint64_t len) {
    (void)h; (void)lane; (void)item; (void)flags; (void)bytes; (void)len; return false;
}
void squid_cstage_worker_done(uint64_t h) { (void)h; }
bool squid_cstage_wait_wave(uint64_t h, const uint32_t *leader_pids, uint32_t leader_count) {
    (void)h; (void)leader_pids; (void)leader_count; return false;
}
void squid_cstage_stop(uint64_t h) { (void)h; }
void squid_cstage_fail(uint64_t h) { (void)h; }
uint32_t squid_cstage_get_meta(uint64_t h, uint32_t item, uint32_t *out_flags) {
    (void)h; (void)item; if (out_flags) *out_flags = 0; return 0;
}
bool squid_cstage_read(uint64_t h, uint32_t item, uint8_t *dst, uint64_t len) {
    (void)h; (void)item; (void)dst; (void)len; return false;
}
#endif
