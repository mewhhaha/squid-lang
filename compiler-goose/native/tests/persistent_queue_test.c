#ifdef PERSIST_WHITEBOX
#include "../check_queue.c"
#endif

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

uint64_t squid_persist_open(uint32_t count);
bool squid_persist_node(uint64_t h, uint32_t id, uint32_t priority);
bool squid_persist_edge(uint64_t h, uint32_t consumer, uint32_t producer);
int64_t squid_persist_claim(uint64_t h);
bool squid_persist_publish(uint64_t h, uint32_t id, uint32_t kind,
                          const uint8_t *bytes, uint64_t len);
int64_t squid_persist_size(uint64_t h, uint32_t id, uint32_t kind);
int64_t squid_persist_wait_interface(uint64_t h, uint32_t id);
int64_t squid_persist_wait_any_core(uint64_t h, uint32_t *out_id);
bool squid_persist_read(uint64_t h, uint32_t id, uint32_t kind, uint8_t *bytes, uint64_t len);
void squid_persist_fail(uint64_t h);
void squid_persist_close(uint64_t h);

static void wait_exit(pid_t pid, int code) {
    int status;
    assert(waitpid(pid, &status, 0) == pid);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == code);
}

static int64_t now_ms(void) {
    struct timespec now;
    assert(clock_gettime(CLOCK_MONOTONIC, &now) == 0);
    return now.tv_sec * INT64_C(1000) + now.tv_nsec / INT64_C(1000000);
}

static void priorities_and_early_release(void) {
    const uint8_t a[] = {1, 2, 3}, b[] = {4, 5, 6};
    uint8_t out[sizeof a];
    uint64_t h = squid_persist_open(4);
    assert(h);
    assert(squid_persist_node(h, 1, 41));
    assert(squid_persist_node(h, 2, 41));
    assert(squid_persist_node(h, 3, 100));
    assert(squid_persist_node(h, 4, 1));
    assert(!squid_persist_node(h, 0, 0) && !squid_persist_edge(h, 5, 1));
    assert(squid_persist_edge(h, 3, 1));
    assert(squid_persist_edge(h, 3, 1));
    assert(squid_persist_claim(h) == 1);
    assert(!squid_persist_node(h, 1, 0) && !squid_persist_edge(h, 2, 1));
    assert(squid_persist_size(h, 1, 1) == 0);
    assert(!squid_persist_publish(h, 1, 2, b, sizeof b));

    int ack[2], start[2];
    assert(pipe(ack) == 0 && pipe(start) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(ack[0]);
        close(start[1]);
        assert(read(start[0], out, 1) == 1);
        close(start[0]);
        assert(squid_persist_claim(h) == 3);
        assert(squid_persist_size(h, 1, 1) == sizeof a);
        assert(squid_persist_read(h, 1, 1, out, sizeof out));
        assert(memcmp(out, a, sizeof out) == 0);
        assert(squid_persist_size(h, 1, 2) == 0);
        assert(!squid_persist_publish(h, 1, 2, b, sizeof b));
        assert(squid_persist_publish(h, 3, 2, b, sizeof b));
        assert(write(ack[1], a, 1) == 1);
        _exit(0);
    }
    close(ack[1]);
    close(start[0]);
    assert(squid_persist_publish(h, 1, 1, a, sizeof a));
    assert(write(start[1], a, 1) == 1);
    close(start[1]);
    assert(read(ack[0], out, 1) == 1);
    close(ack[0]);
    assert(!squid_persist_publish(h, 1, 1, a, sizeof a));
    assert(squid_persist_publish(h, 1, 2, b, sizeof b));
    assert(squid_persist_claim(h) == 2);
    assert(squid_persist_publish(h, 2, 2, b, sizeof b));
    assert(squid_persist_claim(h) == 4);
    assert(squid_persist_publish(h, 4, 2, b, sizeof b));
    assert(squid_persist_claim(h) == 0);
    assert(squid_persist_read(h, 3, 2, out, sizeof out));
    assert(memcmp(out, b, sizeof b) == 0);
    assert(!squid_persist_read(h, 3, 2, out, sizeof out - 1));
    wait_exit(child, 0);
    squid_persist_close(h);
}

static void declaration_publication(void) {
    const uint8_t early = 3, final = 1, core = 2;
    uint64_t h = squid_persist_open(3);
    assert(h && squid_persist_node(h, 1, 3) && squid_persist_node(h, 2, 2));
    assert(squid_persist_node(h, 3, 1));
    assert(squid_persist_edge(h, 2, 1) && squid_persist_edge(h, 3, 1));
    assert(squid_persist_edge(h, 3, 2));
    assert(squid_persist_claim(h) == 1);
    assert(squid_persist_publish(h, 1, 3, &early, 1));
    assert(!squid_persist_publish(h, 1, 2, &core, 1));
    int ack[2];
    assert(pipe(ack) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        close(ack[0]);
        assert(squid_persist_claim(h) == 2);
        uint8_t value;
        assert(squid_persist_read(h, 1, 3, &value, 1) && value == early);
        assert(squid_persist_size(h, 1, 1) == 0);
        assert(write(ack[1], &value, 1) == 1);
        assert(squid_persist_wait_interface(h, 1) == 1);
        assert(squid_persist_read(h, 1, 1, &value, 1) && value == final);
        assert(squid_persist_read(h, 1, 3, &value, 1) && value == early);
        assert(squid_persist_publish(h, 2, 1, &final, 1));
        assert(squid_persist_publish(h, 2, 2, &core, 1));
        _exit(0);
    }
    close(ack[1]);
    uint8_t value;
    assert(read(ack[0], &value, 1) == 1);
    close(ack[0]);
    assert(squid_persist_publish(h, 1, 1, &final, 1));
    assert(squid_persist_publish(h, 1, 2, &core, 1));
    wait_exit(child, 0);
    assert(squid_persist_claim(h) == 3);
    assert(squid_persist_publish(h, 3, 2, &core, 1));
    assert(squid_persist_claim(h) == 0);
    squid_persist_close(h);
}

static void invalid_graphs(void) {
    uint64_t h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0));
    assert(squid_persist_claim(h) == -EINVAL);
    squid_persist_close(h);
    h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_node(h, 2, 0));
    assert(squid_persist_edge(h, 2, 1) && squid_persist_edge(h, 1, 2));
    assert(squid_persist_claim(h) == -EDEADLK);
    squid_persist_close(h);
    h = squid_persist_open(1);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_claim(h) == 1);
    const uint8_t byte = 0;
    assert(!squid_persist_publish(h, 1, 2, &byte, UINT64_MAX));
    assert(squid_persist_claim(h) == -ENOSPC && squid_persist_size(h, 1, 2) == -ENOSPC);
    squid_persist_close(h);
}

static void worker_dies(void) {
    uint64_t h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_node(h, 2, 0));
    assert(squid_persist_edge(h, 2, 1));
    int ack[2];
    assert(pipe(ack) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(ack[0]);
        assert(squid_persist_claim(h) == 1);
        assert(write(ack[1], "x", 1) == 1);
        _exit(37);
    }
    close(ack[1]);
    char byte;
    assert(read(ack[0], &byte, 1) == 1);
    close(ack[0]);
    int64_t start = now_ms();
    assert(squid_persist_claim(h) == -ECHILD);
    assert(now_ms() - start < 1000);
    wait_exit(child, 37);
    squid_persist_close(h);
}

#ifdef PERSIST_WHITEBOX
static void worker_dies_in_metadata(void) {
    uint64_t h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_node(h, 2, 0));
    assert(squid_persist_edge(h, 2, 1));
    int ack[2];
    assert(pipe(ack) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(ack[0]);
        assert(squid_persist_claim(h) == 1);
        assert(persist_lock(persist_queue(h)) == 0);
        assert(write(ack[1], "x", 1) == 1);
        _exit(43);
    }
    close(ack[1]);
    char byte;
    assert(read(ack[0], &byte, 1) == 1);
    close(ack[0]);
    assert(squid_persist_claim(h) == -EOWNERDEAD);
    assert(squid_persist_size(h, 1, 1) == -EOWNERDEAD);
    wait_exit(child, 43);
    squid_persist_close(h);
}
#endif

static void release_on_abort(void) {
    uint64_t h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_node(h, 2, 0));
    assert(squid_persist_edge(h, 2, 1) && squid_persist_claim(h) == 1);
    pid_t child = fork();
    assert(child >= 0);
    int64_t start = now_ms();
    if (child == 0) _exit(squid_persist_claim(h) == -ECANCELED ? 0 : 1);
    usleep(1000);
    squid_persist_fail(h);
    wait_exit(child, 0);
    assert(now_ms() - start < 1000);
    squid_persist_close(h);
}

enum { COUNT = 269, INTERFACE = 97126, CORE = 179058 };

static void bulk_worker(uint64_t h) {
    uint8_t data[CORE];
    int64_t item;
    while ((item = squid_persist_claim(h)) > 0) {
        uint32_t id = (uint32_t)item;
        if (id > 16) {
            for (uint32_t dep = id - 12; dep >= id - 13; --dep) {
                assert(squid_persist_size(h, dep, 1) == INTERFACE);
                assert(squid_persist_read(h, dep, 1, data, INTERFACE));
                for (uint32_t j = 0; j < INTERFACE; ++j)
                    assert(data[j] == (uint8_t)(dep ^ j));
            }
        }
        for (uint32_t j = 0; j < CORE; ++j) data[j] = (uint8_t)(id ^ j);
        assert(squid_persist_publish(h, id, 1, data, INTERFACE));
        assert(squid_persist_publish(h, id, 2, data, CORE));
    }
    assert(item == 0);
}

static void bulk_forks(unsigned width) {
    uint64_t h = squid_persist_open(COUNT);
    assert(h);
    for (uint32_t i = 1; i <= COUNT; ++i) assert(squid_persist_node(h, i, i));
    for (uint32_t i = 17; i <= COUNT; ++i) {
        assert(squid_persist_edge(h, i, i - 12));
        assert(squid_persist_edge(h, i, i - 13));
    }
    pid_t pids[8];
    for (unsigned n = 1; n < width; ++n) {
        pid_t child = fork();
        assert(child >= 0);
        if (child == 0) {
            bulk_worker(h);
            _exit(0);
        }
        pids[n] = child;
    }
    bulk_worker(h);
    for (unsigned n = 1; n < width; ++n) wait_exit(pids[n], 0);
    uint8_t data[CORE];
    for (uint32_t i = 1; i <= COUNT; ++i) {
        assert(squid_persist_size(h, i, 2) == CORE);
        assert(squid_persist_read(h, i, 2, data, CORE));
        for (uint32_t j = 0; j < CORE; ++j)
            assert(data[j] == (uint8_t)(i ^ j));
    }
    squid_persist_close(h);
}

static void wait_any_core_completion_order(void) {
    uint64_t h = squid_persist_open(3);
    assert(h);
    assert(squid_persist_node(h, 1, 10) && squid_persist_node(h, 2, 20) && squid_persist_node(h, 3, 30));
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        int64_t item;
        uint8_t buf[16];
        while ((item = squid_persist_claim(h)) > 0) {
            uint32_t id = (uint32_t)item;
            memset(buf, (int)id, id + 4);
            assert(squid_persist_publish(h, id, 2, buf, id + 4));
        }
        assert(item == 0);
        _exit(0);
    }
    uint32_t seen[4] = {0};
    for (int i = 0; i < 3; ++i) {
        uint32_t id = 0;
        int64_t sz = squid_persist_wait_any_core(h, &id);
        assert(id >= 1 && id <= 3 && !seen[id]);
        assert(sz == (int64_t)(id + 4));
        seen[id] = 1;
    }
    uint32_t done_id = 99;
    assert(squid_persist_wait_any_core(h, &done_id) == 0 && done_id == 0);
    wait_exit(child, 0);
    squid_persist_close(h);
}

static void deadline(void) {
    uint64_t h = squid_persist_open(2);
    assert(h && squid_persist_node(h, 1, 0) && squid_persist_node(h, 2, 0));
    assert(squid_persist_edge(h, 2, 1));
    int ack[2];
    assert(pipe(ack) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(ack[0]);
        assert(squid_persist_claim(h) == 1);
        assert(write(ack[1], "x", 1) == 1);
        pause();
        _exit(17);
    }
    close(ack[1]);
    char byte;
    assert(read(ack[0], &byte, 1) == 1);
    close(ack[0]);
    int64_t start = now_ms();
    assert(squid_persist_claim(h) == -ETIMEDOUT);
    int64_t elapsed = now_ms() - start;
    assert(elapsed >= 14000 && elapsed < 16500);
    assert(kill(child, SIGTERM) == 0);
    int status;
    assert(waitpid(child, &status, 0) == child && WIFSIGNALED(status));
    squid_persist_close(h);
}

static void multi_version_batches(void) {
    uint64_t h = squid_persist_open(2);
    assert(h != 0);
    squid_persist_set_workers(h, 2);
    assert(squid_persist_node(h, 1, 100));
    assert(squid_persist_node(h, 2, 10));
    assert(squid_persist_edge(h, 2, 1));

    // Producer claims node 1 and publishes version 1 declaration batch.
    assert(squid_persist_claim(h) == 1);
    const uint8_t v1[] = "batch-v1";
    assert(squid_persist_publish(h, 1, 3, v1, sizeof(v1) - 1));
    assert(squid_persist_batch_seq(h, 1) == 1);
    assert(squid_persist_batch_size(h, 1, 1) == (int64_t)(sizeof(v1) - 1));
    uint8_t buf[32] = {0};
    assert(squid_persist_read_batch(h, 1, 1, buf, sizeof(v1) - 1));
    assert(memcmp(buf, v1, sizeof(v1) - 1) == 0);

    // Consumer claims node 2 (early-released by batch v1) and waits for v2 with demand hint 42.
    int ack[2];
    assert(pipe(ack) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(ack[0]);
        assert(squid_persist_claim(h) == 2);
        assert(write(ack[1], "a", 1) == 1);
        int64_t next_seq = squid_persist_wait_batch(h, 1, 1, 42);
        assert(next_seq == 2);
        const uint8_t v2[] = "batch-v2-more";
        int64_t sz = squid_persist_batch_size(h, 1, (uint32_t)next_seq);
        assert(sz == (int64_t)(sizeof(v2) - 1));
        uint8_t cbuf[32] = {0};
        assert(squid_persist_read_batch(h, 1, (uint32_t)next_seq, cbuf, (uint64_t)sz));
        assert(memcmp(cbuf, v2, (size_t)sz) == 0);
        // Notify parent we observed v2 before parent publishes full interface.
        assert(write(ack[1], "b", 1) == 1);
        // Waiting beyond v2 should wake with 0 once full interface (kind=1) is published.
        assert(squid_persist_wait_batch(h, 1, 2, 99) == 0);
        const uint8_t done2[] = "c2";
        assert(squid_persist_publish(h, 2, 1, done2, 2));
        assert(squid_persist_publish(h, 2, 2, done2, 2));
        close(ack[1]);
        _exit(0);
    }
    close(ack[1]);
    char ch = 0;
    assert(read(ack[0], &ch, 1) == 1 && ch == 'a');

    // Wait briefly for child to register demand hint 42, then publish v2.
    for (int i = 0; i < 200 && squid_persist_wanted_binding(h, 1) != 42; ++i) {
        struct timespec ts = { .tv_nsec = 1000000 };
        nanosleep(&ts, NULL);
    }
    assert(squid_persist_wanted_binding(h, 1) == 42);
    assert(squid_persist_should_early(h, 1));
    const uint8_t v2[] = "batch-v2-more";
    assert(squid_persist_publish(h, 1, 3, v2, sizeof(v2) - 1));
    assert(squid_persist_batch_seq(h, 1) == 2);
    assert(read(ack[0], &ch, 1) == 1 && ch == 'b');
    close(ack[0]);

    // Publish full interface + core for node 1 to unblock child's second wait.
    const uint8_t done1[] = "c1";
    assert(squid_persist_publish(h, 1, 1, done1, 2));
    assert(squid_persist_publish(h, 1, 2, done1, 2));

    int status = 0;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    squid_persist_close(h);
}

static void streaming_emit_pool(void) {
    uint64_t h = squid_emit_pool_open(4);
    assert(h != 0);
    uint32_t pids[4] = {0};
    for (uint32_t lane = 0; lane < 4; ++lane) {
        pid_t child = fork();
        assert(child >= 0);
        if (child == 0) {
            squid_emit_pool_register(h, lane);
            uint32_t synced = 0;
            uint32_t chunk_sum = 0;
            for (;;) {
                uint32_t q_slot = 0, p_inst = 0, chunks = 0;
                int64_t idx = squid_emit_pool_claim_stream(h, &q_slot, &p_inst, &chunks);
                if (idx < 0) break;
                while (synced < chunks) {
                    uint64_t clen = squid_emit_pool_chunk_len(h, synced);
                    assert(clen == 4);
                    uint8_t cbuf[4] = {0};
                    assert(squid_emit_pool_chunk_read(h, synced, cbuf, clen));
                    chunk_sum += (uint32_t)cbuf[0];
                    synced++;
                }
                uint32_t reply[2] = { p_inst * 7u + 1u, synced };
                squid_emit_pool_publish_job(h, lane, q_slot, (const uint8_t *)reply, sizeof(reply));
            }
            assert(chunk_sum == (synced * (synced + 1u)) / 2u);
            _exit(0);
        }
        pids[lane] = (uint32_t)child;
    }

    // Stream 3 chunks without any global wave barrier between them!
    uint32_t total_pushed = 0;
    for (uint32_t c = 0; c < 3; ++c) {
        uint8_t sbuf[4] = { (uint8_t)(c + 1), 0, 0, 0 };
        uint32_t qslots[32];
        uint32_t pinsts[32];
        for (uint32_t i = 0; i < 32; ++i) {
            qslots[i] = total_pushed + i;
            pinsts[i] = (total_pushed + i) + 100u;
        }
        assert(squid_emit_pool_push_chunk(h, sbuf, sizeof(sbuf), qslots, pinsts, 32));
        total_pushed += 32;
        // Consume half the chunk before pushing the next to exercise concurrent streaming!
        if (c == 0) {
            for (uint32_t q = 0; q < 16; ++q) {
                int64_t sz = squid_emit_pool_wait_job(h, q, pids, 4);
                assert(sz == 8);
                uint32_t out[2] = {0};
                assert(squid_emit_pool_read_job(h, q, (uint8_t *)out, 8));
                assert(out[0] == (q + 100u) * 7u + 1u && out[1] >= 1);
            }
        }
    }
    for (uint32_t q = 16; q < total_pushed; ++q) {
        int64_t sz = squid_emit_pool_wait_job(h, q, pids, 4);
        assert(sz == 8);
        uint32_t out[2] = {0};
        assert(squid_emit_pool_read_job(h, q, (uint8_t *)out, 8));
        uint32_t min_chunk = (q / 32u) + 1u;
        assert(out[0] == (q + 100u) * 7u + 1u && out[1] >= min_chunk);
    }
    squid_emit_pool_stop(h);
    for (uint32_t lane = 0; lane < 4; ++lane) {
        int status = 0;
        assert(waitpid((pid_t)pids[lane], &status, 0) == (pid_t)pids[lane]);
        assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    }
    squid_emit_pool_close(h);
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "deadline") == 0) {
        alarm(20);
        deadline();
        return 0;
    }
    alarm(8);
    for (unsigned attempt = 0; attempt < 4; ++attempt) {
        priorities_and_early_release();
        declaration_publication();
        multi_version_batches();
        streaming_emit_pool();
        invalid_graphs();
        worker_dies();
#ifdef PERSIST_WHITEBOX
        worker_dies_in_metadata();
#endif
        release_on_abort();
        wait_any_core_completion_order();
        bulk_forks(1);
        bulk_forks(4);
        bulk_forks(8);
    }
}
