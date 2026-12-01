#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef int32_t (*HostCallback)(void *, void *, uint32_t, uint64_t, uint64_t, uint64_t *);

void *blot_aot_new(void *, HostCallback, uint64_t, uint8_t *);
void blot_aot_drop(void *);
int32_t blot_aot_call_export(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
int32_t blot_aot_call_finish_invocation(void *, int32_t *, uint8_t *);
void blot_aot_active_mem_data(void *, uint8_t **, size_t *);
int32_t blot_aot_active_allocate(void *, int32_t, int32_t *, uint8_t *);

int32_t replay_bevy(const uint8_t *, size_t, int32_t (*)(void *, const uint8_t *, size_t), void *);

struct Replay {
    int tape;
    FILE *output;
    size_t input_size;
    size_t output_size;
    uint64_t write_ns;
    uint32_t ticks;
};

static off_t tape_length(int tape) {
    struct stat status;
    if (fstat(tape, &status)) {
        return -1;
    }
    if (S_ISREG(status.st_mode)) {
        return status.st_size;
    }
    off_t length = lseek(tape, 0, SEEK_END);
    if (length < 0 || lseek(tape, 0, SEEK_SET) < 0) {
        return -1;
    }
    return length;
}

static uint64_t monotonic_ns(void) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time)) {
        abort();
    }
    return (uint64_t)time.tv_sec * 1000000000 + time.tv_nsec;
}

static int32_t write_checkpoint(void *context, const uint8_t *bytes, size_t size) {
    struct Replay *replay = context;
    uint64_t start = monotonic_ns();
    if (fwrite(bytes, 1, size, replay->output) != size) {
        return 1;
    }
    replay->write_ns += monotonic_ns() - start;
    replay->output_size += size;
    return 0;
}

static bool read_tape(struct Replay *replay, uint8_t *input) {
    size_t offset = 0;
    while (offset < replay->input_size) {
        ssize_t count = read(replay->tape, input + offset, replay->input_size - offset);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            break;
        }
        offset += (size_t)count;
    }
    int closed = close(replay->tape);
    replay->tape = -1;
    if (offset != replay->input_size || closed) {
        return false;
    }
    memcpy(&replay->ticks, input + 4, 4);
    return true;
}

static uint8_t *packet(void *active, uint64_t offset, size_t size, size_t *available) {
    uint8_t *memory = NULL;
    size_t length = 0;
    blot_aot_active_mem_data(active, &memory, &length);
    if (!memory || offset > length || size > length - offset) {
        return NULL;
    }
    *available = length - offset;
    return memory + offset;
}

static int32_t exchange(void *context, void *active, uint32_t import, uint64_t token,
                        uint64_t argument, uint64_t *result) {
    if (import != 0 || token != 1) {
        return 1;
    }
    struct Replay *replay = context;
    size_t available;
    uint8_t *input = packet(active, argument, 4, &available);
    if (!input) {
        return 1;
    }
    uint32_t words;
    memcpy(&words, input, 4);
    if (replay->tape >= 0) {
        if (words != 0) {
            return 1;
        }
        int32_t destination;
        uint8_t trap = 0;
        size_t bytes = replay->input_size + 4;
        if (blot_aot_active_allocate(active, (int32_t)bytes, &destination, &trap)) {
            return 1;
        }
        uint8_t *reply = packet(active, (uint32_t)destination, bytes, &available);
        if (!reply || !read_tape(replay, reply + 4)) {
            return 1;
        }
        uint32_t count = (uint32_t)(replay->input_size / 4);
        memcpy(reply, &count, 4);
        *result = (uint32_t)destination;
        return 0;
    }

    uint64_t size = (uint64_t)words * 4;
    if (words < 2 || size > available - 4 || write_checkpoint(replay, input + 4, (size_t)size)) {
        return 1;
    }
    // The guest serialized the checkpoint to transport. Reuse its consumed
    // packet for the empty acknowledgement.
    uint32_t empty = 0;
    memcpy(input, &empty, 4);
    *result = argument;
    return 0;
}

static int run_guest(void *guest) {
    uint64_t result;
    uint8_t trap = 0;
    int call_status = blot_aot_call_export(guest, (const uint8_t *)"replay", 6, 1, &result, &trap);
    uint8_t finish_trap = 0;
    int32_t finished;
    int finish_status = blot_aot_call_finish_invocation(guest, &finished, &finish_trap);
    if (call_status || finish_status) {
        fprintf(stderr, "replay call %d/%u, finish %d/%u\n", call_status, trap, finish_status, finish_trap);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 4 || (strcmp(argv[1], "squid") && strcmp(argv[1], "rust"))) {
        fprintf(stderr, "usage: replay-native squid|rust OUTPUT TAPE\n");
        return 2;
    }
    bool squid = strcmp(argv[1], "squid") == 0;
    struct Replay replay = {.tape = -1};
    uint8_t trap = 0;
    void *guest = squid ? blot_aot_new(&replay, exchange, 0, &trap) : NULL;
    if (squid && !guest) {
        fprintf(stderr, "cannot instantiate replay guest (trap %u)\n", trap);
        return 2;
    }

    uint8_t *input = NULL;
    int status = 2;
    replay.tape = open(argv[3], O_RDONLY);
    off_t length = replay.tape < 0 ? -1 : tape_length(replay.tape);
    if (length < 8 || length % 4 || length > INT32_MAX - 4) {
        fprintf(stderr, "invalid replay tape\n");
        goto cleanup;
    }
    replay.input_size = (size_t)length;
    replay.output = fopen(argv[2], "wb");
    char buffer[65536];
    if (!replay.output || setvbuf(replay.output, buffer, _IOFBF, sizeof(buffer))) {
        fprintf(stderr, "cannot open checkpoint output\n");
        goto cleanup;
    }

    uint64_t start = monotonic_ns();
    int exit_code;
    if (squid) {
        exit_code = run_guest(guest);
    } else {
        input = malloc(replay.input_size);
        if (!input || !read_tape(&replay, input)) {
            fprintf(stderr, "cannot load replay tape\n");
            goto cleanup;
        }
        exit_code = replay_bevy(input, replay.input_size, write_checkpoint, &replay);
    }
    double elapsed = (double)(monotonic_ns() - start - replay.write_ns) / 1000000.0;
    if (!exit_code && replay.tape < 0 && !fflush(replay.output)) {
        fprintf(stderr, "ticks=%u replay_ms=%.3f ms_per_tick=%.4f checkpoint_bytes=%zu\n",
                replay.ticks, elapsed, replay.ticks ? elapsed / replay.ticks : 0, replay.output_size);
        status = 0;
    }

cleanup:
    if (replay.tape >= 0) {
        close(replay.tape);
    }
    if (replay.output) {
        if (fclose(replay.output)) {
            status = 2;
        }
        if (status) {
            remove(argv[2]);
        }
    }
    free(input);
    if (guest) {
        blot_aot_drop(guest);
    }
    return status;
}
