// Goose os has no subprocess API. This adapter only launches argument
// vectors and transports bytes. Files let a child finish while the editor
// is busy, even if the response would fill a pipe.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
#endif

typedef struct { char *data; int64_t len; } Bytes;
typedef struct {
    FILE *output, *input, *errors;
#ifdef _WIN32
    HANDLE pid;
#else
    pid_t pid;
#endif
} Child;

#ifdef _WIN32
// Quote arguments using the Windows CRT backslash and quote rules.
static wchar_t *command_line(Bytes args) {
    char *buf = calloc(3 * args.len + 1, 1);
    if (!buf) return NULL;
    char *p = buf;
    for (int64_t i = 0; i < args.len;) {
        if (i) *p++ = ' ';
        *p++ = '"';
        while (args.data[i]) {
            int64_t start = i;
            while (args.data[i] == '\\') i++;
            size_t n = i - start;
            if (args.data[i] == '"' || !args.data[i]) n *= 2;
            memset(p, '\\', n);
            p += n;
            if (!args.data[i]) break;
            if (args.data[i] == '"') *p++ = '\\';
            *p++ = args.data[i++];
        }
        *p++ = '"';
        i++;
    }
    wchar_t *w = calloc(p - buf + 1, sizeof(*w));
    if (w && !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, buf, -1, w, p - buf + 1)) {
        free(w);
        w = NULL;
    }
    free(buf);
    return w;
}
#endif

static int launch(Child *child, Bytes args, FILE *in, FILE *out, int64_t capture) {
    if (capture && !(child->errors = tmpfile())) return 0;
#ifdef _WIN32
    STARTUPINFOW si = {0};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = (HANDLE)_get_osfhandle(_fileno(in));
    si.hStdOutput = (HANDLE)_get_osfhandle(_fileno(out));
    si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    if (capture) {
        si.hStdError = (HANDLE)_get_osfhandle(_fileno(child->errors));
        SetHandleInformation(si.hStdError, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    }
    SetHandleInformation(si.hStdInput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    SetHandleInformation(si.hStdOutput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    PROCESS_INFORMATION pi;
    wchar_t *cmd = command_line(args);
    int ok = cmd && CreateProcessW(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
    free(cmd);
    SetHandleInformation(si.hStdInput, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(si.hStdOutput, HANDLE_FLAG_INHERIT, 0);
    if (capture) SetHandleInformation(si.hStdError, HANDLE_FLAG_INHERIT, 0);
    if (!ok) return 0;
    CloseHandle(pi.hThread);
    child->pid = pi.hProcess;
#else
    fcntl(fileno(in), F_SETFD, FD_CLOEXEC);
    fcntl(fileno(out), F_SETFD, FD_CLOEXEC);
    size_t count = 0;
    for (int64_t i = 0; i < args.len; i++) count += args.data[i] == 0;
    char **argv = calloc(count + 1, sizeof(*argv));
    if (!argv) return 0;
    size_t j = 0;
    for (int64_t i = 0; i < args.len; i++) {
        if (!i || !args.data[i-1]) argv[j++] = args.data + i;
    }
    posix_spawn_file_actions_t actions;
    int err = posix_spawn_file_actions_init(&actions);
    if (!err) {
        err = posix_spawn_file_actions_adddup2(&actions, fileno(in), STDIN_FILENO);
        if (!err) err = posix_spawn_file_actions_adddup2(&actions, fileno(out), STDOUT_FILENO);
        if (!err && capture) {
            fcntl(fileno(child->errors), F_SETFD, FD_CLOEXEC);
            err = posix_spawn_file_actions_adddup2(&actions, fileno(child->errors), STDERR_FILENO);
        }
        if (!err) err = posix_spawnp(&child->pid, argv[0], &actions, NULL, argv, environ);
        posix_spawn_file_actions_destroy(&actions);
    }
    free(argv);
    if (err) return 0;
#endif
    return 1;
}

int64_t squid_start(Bytes args, Bytes input, int64_t capture) {
    if (!args.len || !args.data[0] || args.data[args.len - 1]) return 0;
    Child *child = calloc(1, sizeof(*child));
    if (!child) return 0;
    FILE *in = tmpfile();
    child->output = tmpfile();
    if (!in || !child->output || (input.len && fwrite(input.data, 1, input.len, in) != (size_t)input.len)) goto fail;
    rewind(in);
    if (!launch(child, args, in, child->output, capture)) goto fail;
    fclose(in);
    return (intptr_t)child;
fail:
    if (in) fclose(in);
    if (child->output) fclose(child->output);
    if (child->errors) fclose(child->errors);
    free(child);
    return 0;
}

// mode 0 polls, 1 waits, 2 cancels. Once finished, read then close.
int64_t squid_wait(int64_t id, int64_t mode) {
    Child *child = (Child *)(intptr_t)id;
    int code = 1;
#ifdef _WIN32
    if (mode == 2) TerminateProcess(child->pid, 1);
    if (WaitForSingleObject(child->pid, mode ? INFINITE : 0) == WAIT_TIMEOUT) return -1;
    DWORD status;
    if (GetExitCodeProcess(child->pid, &status)) code = status & 255;
    CloseHandle(child->pid);
#else
    if (mode == 2) kill(child->pid, SIGKILL);
    int status;
    pid_t result;
    do { result = waitpid(child->pid, &status, mode ? 0 : WNOHANG); } while (result < 0 && errno == EINTR);
    if (!result) return -1;
    if (result > 0 && WIFEXITED(status)) code = WEXITSTATUS(status);
#endif
    if (!child->input) rewind(child->output);
    if (child->errors) rewind(child->errors);
    return code;
}

int64_t squid_read(int64_t id, Bytes out, int64_t errors) {
    Child *child = (Child *)(intptr_t)id;
    FILE *stream = child->output;
    if (errors) stream = child->errors;
    return fread(out.data, 1, out.len, stream);
}

void squid_close(int64_t id) {
    Child *child = (Child *)(intptr_t)id;
    fclose(child->output);
    if (child->input) fclose(child->input);
    if (child->errors) fclose(child->errors);
    free(child);
}

void squid_stdio(void) {
    setvbuf(stdin, NULL, _IONBF, 0);
#ifndef _WIN32
    signal(SIGPIPE, SIG_IGN);
#endif
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
}

int64_t squid_ready(int64_t ms) {
#ifdef _WIN32
    HANDLE h = GetStdHandle(STD_INPUT_HANDLE);
    if (GetFileType(h) != FILE_TYPE_PIPE) return 1;
    DWORD available;
    if (!PeekNamedPipe(h, NULL, 0, NULL, &available, NULL) || available) return 1;
    Sleep(ms);
    return 0;
#else
    struct pollfd fd = {STDIN_FILENO, POLLIN, 0};
    return poll(&fd, 1, ms) > 0;
#endif
}

#ifndef _WIN32
#include <sys/stat.h>
#endif
int64_t squid_output_size(int64_t id) {
    Child *child = (Child *)(intptr_t)id;
#ifdef _WIN32
    return _filelengthi64(_fileno(child->output));
#else
    struct stat s;
    if (fstat(fileno(child->output), &s)) return -1;
    return s.st_size;
#endif
}

// Full-duplex streams for a long-lived compiler session.
static int channel(FILE **reader, FILE **writer) {
    int pair[2];
#ifdef _WIN32
    if (_pipe(pair, 65536, _O_BINARY | _O_NOINHERIT)) return 0;
#else
    if (pipe(pair)) return 0;
    fcntl(pair[0], F_SETFD, FD_CLOEXEC);
    fcntl(pair[1], F_SETFD, FD_CLOEXEC);
#endif
    *reader = fdopen(pair[0], "rb");
    *writer = fdopen(pair[1], "wb");
    if (!*reader || !*writer) {
#ifdef _WIN32
        if (!*reader) _close(pair[0]);
        if (!*writer) _close(pair[1]);
#else
        if (!*reader) close(pair[0]);
        if (!*writer) close(pair[1]);
#endif
        return 0;
    }
    return 1;
}

int64_t squid_channel(Bytes args, int64_t capture) {
    if (!args.len || !args.data[0] || args.data[args.len - 1]) return 0;
    Child *child = calloc(1, sizeof(*child));
    if (!child) return 0;
    FILE *in = NULL, *out = NULL;
    int ok = channel(&in, &child->input) && channel(&child->output, &out)
        && launch(child, args, in, out, capture);
    if (in) fclose(in);
    if (out) fclose(out);
    if (!ok) {
        if (child->input) fclose(child->input);
        if (child->output) fclose(child->output);
        if (child->errors) fclose(child->errors);
        free(child);
        return 0;
    }
    setvbuf(child->output, NULL, _IONBF, 0);
    return (intptr_t)child;
}

int64_t squid_send(int64_t id, Bytes bytes) {
    Child *child = (Child *)(intptr_t)id;
    return fwrite(bytes.data, 1, bytes.len, child->input) == (size_t)bytes.len
        && !fflush(child->input);
}

int64_t squid_available(int64_t id, int64_t timeout) {
    Child *child = (Child *)(intptr_t)id;
#ifdef _WIN32
    HANDLE h = (HANDLE)_get_osfhandle(_fileno(child->output));
    DWORD n;
    do {
        if (!PeekNamedPipe(h, NULL, 0, NULL, &n, NULL) || n) return 1;
        if (timeout) Sleep(1);
    } while (timeout-- > 0);
    return 0;
#else
    struct pollfd fd = {fileno(child->output), POLLIN, 0};
    return poll(&fd, 1, timeout) > 0;
#endif
}

int64_t squid_cwd(Bytes buffer) {
#ifdef _WIN32
    wchar_t cwd[32768];
    DWORD n = GetCurrentDirectoryW(32768, cwd);
    if (!n || n >= 32768) return 0;
    return WideCharToMultiByte(CP_UTF8, 0, cwd, n, buffer.data, buffer.len, NULL, NULL);
#else
    if (!getcwd(buffer.data, buffer.len)) return 0;
    return strlen(buffer.data);
#endif
}

// Resolve both paths through the OS. Collapsing ".." lexically would
// silently approve a different standard library behind a directory link.
_Bool squid_same_location(Bytes a, Bytes b) {
    if (!a.len || !b.len || a.data[a.len-1] || b.data[b.len-1]) return 0;
#ifdef _WIN32
    BY_HANDLE_FILE_INFORMATION info[2];
    for (int i = 0; i < 2; i++) {
        wchar_t name[32768];
        if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, i ? b.data : a.data, -1, name, 32768)) return 0;
        HANDLE h = CreateFileW(name, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (h == INVALID_HANDLE_VALUE) return 0;
        BOOL ok = GetFileInformationByHandle(h, &info[i]);
        CloseHandle(h);
        if (!ok) return 0;
    }
    return info[0].dwVolumeSerialNumber == info[1].dwVolumeSerialNumber &&
           info[0].nFileIndexHigh == info[1].nFileIndexHigh && info[0].nFileIndexLow == info[1].nFileIndexLow;
#else
    struct stat x, y;
    return stat(a.data, &x) == 0 && stat(b.data, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
#endif
}

// Inspect one path component without following links. The generator reader
// only accepts regular project files. A virtual output may be missing.
int64_t squid_path_kind(Bytes path) {
    if (!path.len || path.data[path.len-1]) return -1;
#ifdef _WIN32
    wchar_t name[32768];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path.data, -1, name, 32768)) return -1;
    DWORD attr = GetFileAttributesW(name);
    if (attr == INVALID_FILE_ATTRIBUTES) {
        DWORD err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) return 0;
        return -1;
    }
    if (attr & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) return -1;
    if (attr & FILE_ATTRIBUTE_DIRECTORY) return 2;
#else
    struct stat s;
    if (lstat(path.data, &s)) {
        if (errno == ENOENT) return 0;
        return -1;
    }
    if (S_ISDIR(s.st_mode)) return 2;
    if (!S_ISREG(s.st_mode)) return -1;
#endif
    return 1;
}

// Parser pool leases are local to the single-threaded editor process.
uint64_t squid_owner_id(void) {
    static uint64_t next = 1;
    return next == UINT64_MAX ? 0 : next++;
}

_Bool squid_equal_bytes(const uint8_t *a, const uint8_t *b, uint64_t n) {
    return memcmp(a, b, (size_t)n) == 0;
}
