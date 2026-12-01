#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif

typedef int32_t (*ReadCallback)(void *, void *, uint32_t, uint64_t, uint64_t, uint64_t *);
typedef void *(*New)(void *, ReadCallback, uint64_t, uint8_t *);
typedef void (*Drop)(void *);
typedef void (*Memory)(void *, uint8_t **, size_t *);
typedef int32_t (*Call)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
typedef int32_t (*Allocate)(void *, int32_t, int32_t *, uint8_t *);

enum { STREAM_HEADER = 5, WINDOW = 16384 };
struct Stream {
    int fd;
    Memory memory;
    Allocate allocate;
    size_t capacity;
    size_t length;
    uint32_t offset;
    bool allocated;
};

static uint8_t *view(Memory mem, void *instance, uint64_t offset, size_t length) {
    uint8_t *data = NULL;
    size_t size = 0;
    mem(instance, &data, &size);
    if (!data || offset > size || length > size - (size_t)offset) {
        return NULL;
    }
    return data + offset;
}

// The callback owns one reusable transport window. The guest copies each
// reply before calling back with the number of bytes consumed.
static int32_t read_reply(void *context, void *active, uint32_t index, uint64_t token,
                          uint64_t consumed, uint64_t *result) {
    struct Stream *stream = context;
    if (index != 0 || token != 1 || consumed > stream->length) {
        return 1;
    }
    const size_t tail = stream->length - consumed;
    uint8_t *saved = NULL;
    if (!stream->allocated || tail == stream->capacity) {
        // A full unfinished record must survive allocation of a larger window.
        if (tail) {
            uint8_t *previous = view(stream->memory, active, stream->offset, STREAM_HEADER + tail);
            if (!previous || stream->capacity > ((size_t)INT32_MAX - STREAM_HEADER - 3) / 2) {
                return 1;
            }
            saved = malloc(tail);
            if (!saved) {
                return 1;
            }
            memcpy(saved, previous + STREAM_HEADER, tail);
            stream->capacity *= 2;
        }
        uint8_t trap = 0;
        int32_t offset = 0;
        const size_t aligned = (stream->capacity + STREAM_HEADER + 3) & ~(size_t)3;
        if (stream->allocate(active, (int32_t)aligned, &offset, &trap) != 0) {
            free(saved);
            return 1;
        }
        stream->offset = (uint32_t)offset;
        stream->allocated = true;
    }
    uint8_t *packet = view(stream->memory, active, stream->offset, STREAM_HEADER + stream->capacity);
    if (!packet) {
        free(saved);
        return 1;
    }
    if (saved) {
        memcpy(packet + STREAM_HEADER, saved, tail);
        free(saved);
    } else if (tail) {
        memmove(packet + STREAM_HEADER, packet + STREAM_HEADER + consumed, tail);
    }
    size_t length = tail;
    while (length < stream->capacity) {
        ssize_t count = read(stream->fd, packet + STREAM_HEADER + length, stream->capacity - length);
        if (count < 0) {
            if (errno == EINTR) {
                continue;
            }
            return 1;
        }
        if (!count) {
            break;
        }
        length += (size_t)count;
    }
    const uint32_t length_with_flag = (uint32_t)length + 1;
    memcpy(packet, &length_with_flag, 4);
    packet[4] = length != stream->capacity;
    stream->length = length;
    *result = stream->offset;
    return 0;
}

static bool publish(const char *path, const uint8_t *data, size_t length) {
    FILE *out = fopen(path, "wb");
    if (!out) {
        return false;
    }
    bool ok = fwrite(data, 1, length, out) == length;
    return fclose(out) == 0 && ok;
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: byte-stream-native MODULE EXPORT OUTPUT INPUT\n");
        return 2;
    }
#ifdef __linux__
    // Short-lived guests need only a few pages of their reserved stack.
    // Request base pages for this process before it instantiates the guest.
    (void)prctl(PR_SET_THP_DISABLE, 1UL, 0UL, 0UL, 0UL);
#endif
    void *lib = dlopen(argv[1], RTLD_LOCAL | RTLD_LAZY);
    if (!lib) {
        fprintf(stderr, "%s\n", dlerror());
        return 2;
    }
    New new = (New)dlsym(lib, "blot_aot_new");
    Drop drop = (Drop)dlsym(lib, "blot_aot_drop");
    Call call = (Call)dlsym(lib, "blot_aot_call_export");
    Memory memory = (Memory)dlsym(lib, "blot_aot_mem_data");
    struct Stream stream = {
        .memory = (Memory)dlsym(lib, "blot_aot_active_mem_data"),
        .allocate = (Allocate)dlsym(lib, "blot_aot_active_allocate"),
        .capacity = WINDOW,
    };
    if (!new || !drop || !call || !memory || !stream.memory || !stream.allocate) {
        fputs("missing Wtime guest exports\n", stderr);
        dlclose(lib);
        return 2;
    }
    stream.fd = open(argv[4], O_RDONLY | O_CLOEXEC);
    if (stream.fd < 0) {
        perror(argv[4]);
        dlclose(lib);
        return 2;
    }

    uint8_t trap = 0;
    void *instance = new(&stream, read_reply, 0, &trap);
    if (!instance) {
        fprintf(stderr, "cannot instantiate stream guest (trap %u)\n", trap);
        close(stream.fd);
        dlclose(lib);
        return 2;
    }

    const char *entry = argv[2];
    uint64_t response = 0;
    uint8_t *copied = NULL;
    uint32_t length = 0;
    int status = call(instance, (const uint8_t *)entry, strlen(entry), 1, &response, &trap);
    if (status == 0) {
        uint8_t *header = view(memory, instance, response, 4);
        if (header) {
            memcpy(&length, header, 4);
            uint8_t *bytes = view(memory, instance, response + 4, length);
            if (bytes) {
                copied = malloc(length ? length : 1);
                if (copied) {
                    memcpy(copied, bytes, length);
                }
            }
        }
    } else {
        fprintf(stderr, "stream guest call failed (status %d, trap %u)\n", status, trap);
    }

    // Consume the array before finishing the invocation. Publish only after
    // both the entry and the finish hook have succeeded.
    static const uint8_t finish[] = "blot:finish_invocation";
    uint64_t finished = 0;
    int cleanup = call(instance, finish, sizeof(finish) - 1, 0, &finished, &trap);
    drop(instance);
    dlclose(lib);
    close(stream.fd);
    bool wrote = cleanup == 0 && copied && publish(argv[3], copied, length);
    free(copied);
    return wrote ? 0 : 2;
}
