// Linux test harness for PythonBridge.c: drives the bridge the same way the Swift
// layer does (callbacks + stdin pipe + interrupt from another thread).
//   bridge_harness <script> <cwd> <app_dir> <site_dir> [options]
//   options: --stdin "text"  --keep-stdin-open  --interrupt-ms N  --twice
//            --call fn --arg json   (call atharv_runner.fn instead of running)
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "../ATHARVCode/Runtime/PythonBridge.h"

static int g_stdin_read_fd = -1;

static void on_write(int stream, const char *utf8, size_t length, void *context) {
    (void)context;
    fwrite(utf8, 1, length, stream == 2 ? stderr : stdout);
    fflush(stream == 2 ? stderr : stdout);
}

static long on_read(char *buffer, size_t capacity, void *context) {
    (void)context;
    ssize_t count = read(g_stdin_read_fd, buffer, capacity);
    return count < 0 ? -1 : (long)count;
}

static int g_interrupt_ms = 0;
static int g_stdin_write_fd = -1;

static void *interrupter(void *unused) {
    (void)unused;
    usleep((useconds_t)g_interrupt_ms * 1000);
    atharv_py_interrupt();
    if (g_stdin_write_fd >= 0) close(g_stdin_write_fd), g_stdin_write_fd = -1;
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 5) { fprintf(stderr, "usage\n"); return 2; }
    const char *script = argv[1], *cwd = argv[2], *app_dir = argv[3], *site_dir = argv[4];
    const char *stdin_text = "", *call_fn = NULL, *call_arg = "";
    int keep_open = 0, twice = 0;
    for (int i = 5; i < argc; i++) {
        if (!strcmp(argv[i], "--stdin") && i + 1 < argc) stdin_text = argv[++i];
        else if (!strcmp(argv[i], "--keep-stdin-open")) keep_open = 1;
        else if (!strcmp(argv[i], "--interrupt-ms") && i + 1 < argc) g_interrupt_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--twice")) twice = 1;
        else if (!strcmp(argv[i], "--call") && i + 1 < argc) call_fn = argv[++i];
        else if (!strcmp(argv[i], "--arg") && i + 1 < argc) call_arg = argv[++i];
    }

    char paths[2048];
    snprintf(paths, sizeof paths, "%s", app_dir);
    setenv("ATHARV_SITE_PACKAGES", site_dir, 1);

    char error[512] = "";
    if (atharv_py_initialize(NULL, paths, error, sizeof error) != 0) {
        fprintf(stderr, "INIT FAILED: %s\n", error);
        return 3;
    }
    if (call_fn) {
        char out[8192];
        int rc = atharv_py_call(call_fn, call_arg, out, sizeof out);
        printf("CALL rc=%d out=%s\n", rc, out);
        return rc;
    }

    int runs = twice ? 2 : 1, code = 0;
    for (int run = 0; run < runs; run++) {
        int fds[2];
        if (pipe(fds) != 0) return 4;
        g_stdin_read_fd = fds[0];
        g_stdin_write_fd = fds[1];
        if (*stdin_text) { ssize_t w = write(fds[1], stdin_text, strlen(stdin_text)); (void)w; }
        if (!keep_open) { close(fds[1]); g_stdin_write_fd = -1; }
        pthread_t thread;
        if (g_interrupt_ms > 0) pthread_create(&thread, NULL, interrupter, NULL);
        code = atharv_py_run_file(script, cwd, on_write, on_read, NULL, error, sizeof error);
        if (g_interrupt_ms > 0) pthread_join(thread, NULL);
        if (code < 0) fprintf(stderr, "RUN FAILED: %s\n", error);
        printf("EXIT=%d\n", code);
        close(fds[0]);
        if (g_stdin_write_fd >= 0) close(g_stdin_write_fd);
    }
    return 0;
}
