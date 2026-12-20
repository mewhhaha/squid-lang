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
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
#endif

typedef struct { char *data; int64_t len; } Bytes;
typedef struct {
    FILE *output;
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

int64_t squid_start(Bytes args, Bytes input) {
    if (!args.len || !args.data[0] || args.data[args.len - 1]) return 0;
    Child *child = calloc(1, sizeof(*child));
    if (!child) return 0;
    FILE *in = tmpfile();
    child->output = tmpfile();
    if (!in || !child->output || (input.len && fwrite(input.data, 1, input.len, in) != input.len)) goto fail;
    rewind(in);
#ifdef _WIN32
    STARTUPINFOW si = {0};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = (HANDLE)_get_osfhandle(_fileno(in));
    si.hStdOutput = (HANDLE)_get_osfhandle(_fileno(child->output));
    si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    SetHandleInformation(si.hStdInput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    SetHandleInformation(si.hStdOutput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    PROCESS_INFORMATION pi;
    wchar_t *cmd = command_line(args);
    int ok = cmd && CreateProcessW(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
    free(cmd);
    if (!ok) goto fail;
    CloseHandle(pi.hThread);
    child->pid = pi.hProcess;
#else
    size_t count = 0;
    for (int64_t i = 0; i < args.len; i++) count += args.data[i] == 0;
    char **argv = calloc(count + 1, sizeof(*argv));
    if (!argv) goto fail;
    size_t j = 0;
    for (int64_t i = 0; i < args.len; i++) {
        if (!i || !args.data[i-1]) argv[j++] = args.data + i;
    }
    posix_spawn_file_actions_t actions;
    int err = posix_spawn_file_actions_init(&actions);
    if (!err) {
        err = posix_spawn_file_actions_adddup2(&actions, fileno(in), STDIN_FILENO);
        if (!err) err = posix_spawn_file_actions_adddup2(&actions, fileno(child->output), STDOUT_FILENO);
        if (!err) err = posix_spawn(&child->pid, argv[0], &actions, NULL, argv, environ);
        posix_spawn_file_actions_destroy(&actions);
    }
    free(argv);
    if (err) goto fail;
#endif
    fclose(in);
    return (intptr_t)child;
fail:
    if (in) fclose(in);
    if (child->output) fclose(child->output);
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
    rewind(child->output);
    return code;
}

int64_t squid_read(int64_t id, Bytes out) {
    Child *child = (Child *)(intptr_t)id;
    return fread(out.data, 1, out.len, child->output);
}

void squid_close(int64_t id) {
    Child *child = (Child *)(intptr_t)id;
    fclose(child->output);
    free(child);
}

void squid_stdio(void) {
    setvbuf(stdin, NULL, _IONBF, 0);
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
