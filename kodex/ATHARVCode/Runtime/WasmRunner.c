// WasmRunner.c – embeds WAMR (interpreter only) to execute WASI programs.
#include "WasmRunner.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "wasm_export.h"

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static bool g_runtime_ready = false;
static wasm_module_inst_t g_active_instance = NULL;
/* Per-invocation stop flag. Always cleared at the start of atharv_wasm_run so a
 * prior Stop cannot cancel an unrelated later program. */
static volatile int g_stop_requested = 0;

static void put_error(char *error, size_t capacity, const char *prefix, const char *detail) {
    if (error && capacity > 0) {
        snprintf(error, capacity, "%s%s%s", prefix ? prefix : "",
                 (prefix && detail) ? ": " : "", detail ? detail : "");
    }
}

static bool ensure_runtime(char *error, size_t capacity) {
    pthread_mutex_lock(&g_lock);
    if (!g_runtime_ready) {
        RuntimeInitArgs init;
        memset(&init, 0, sizeof init);
        init.mem_alloc_type = Alloc_With_System_Allocator;
        if (wasm_runtime_full_init(&init)) {
            g_runtime_ready = true;
        }
    }
    bool ready = g_runtime_ready;
    pthread_mutex_unlock(&g_lock);
    if (!ready) put_error(error, capacity, "WAMR runtime initialisation failed", NULL);
    return ready;
}

static int dup_fd(int fd) {
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    return copy;
}

static void close_if_open(int fd) {
    if (fd >= 0 && fcntl(fd, F_GETFD) != -1) close(fd);
}

int atharv_wasm_run(const uint8_t *wasm, size_t wasm_size, const char *host_dir,
                    int stdin_fd, int stdout_fd, int stderr_fd, uint32_t stack_bytes,
                    char *error, size_t error_capacity, int *exit_code) {
    if (exit_code) *exit_code = -1;
    if (!wasm || wasm_size == 0) {
        put_error(error, error_capacity, "Empty WebAssembly module", NULL);
        return ATHARV_WASM_LOAD_ERROR;
    }
    if (!ensure_runtime(error, error_capacity)) return ATHARV_WASM_LOAD_ERROR;

    g_stop_requested = 0;
    char detail[256] = "";
    int result = ATHARV_WASM_LOAD_ERROR;

    // WAMR keeps pointers into the buffer while the module is loaded.
    uint8_t *image = (uint8_t *)malloc(wasm_size);
    if (!image) {
        put_error(error, error_capacity, "Out of memory copying module", NULL);
        return ATHARV_WASM_LOAD_ERROR;
    }
    memcpy(image, wasm, wasm_size);

    int in_copy = dup_fd(stdin_fd), out_copy = dup_fd(stdout_fd), err_copy = dup_fd(stderr_fd);
    wasm_module_t module = NULL;
    wasm_module_inst_t instance = NULL;

    if (in_copy < 0 || out_copy < 0 || err_copy < 0) {
        put_error(error, error_capacity, "Could not duplicate stdio descriptors", strerror(errno));
        goto cleanup;
    }

    module = wasm_runtime_load(image, (uint32_t)wasm_size, detail, sizeof detail);
    if (!module) {
        put_error(error, error_capacity, "Invalid WebAssembly module", detail);
        goto cleanup;
    }

    char map_root[1100], map_cwd[1100];
    snprintf(map_root, sizeof map_root, "/::%s", host_dir);
    snprintf(map_cwd, sizeof map_cwd, ".::%s", host_dir);
    const char *map_dirs[] = { map_root, map_cwd };
    char program_name[] = "main";
    char *argv[] = { program_name };
    wasm_runtime_set_wasi_args_ex(module, NULL, 0, map_dirs, 2, NULL, 0, argv, 1,
                                  (int64_t)in_copy, (int64_t)out_copy, (int64_t)err_copy);

    instance = wasm_runtime_instantiate(module, stack_bytes ? stack_bytes : 2u * 1024 * 1024,
                                        0, detail, sizeof detail);
    if (!instance) {
        put_error(error, error_capacity, "Could not start program", detail);
        goto cleanup;
    }

    pthread_mutex_lock(&g_lock);
    g_active_instance = instance;
    int stop_early = g_stop_requested;
    pthread_mutex_unlock(&g_lock);

    bool ok = !stop_early && wasm_application_execute_main(instance, 1, argv);
    (void)ok;

    pthread_mutex_lock(&g_lock);
    g_active_instance = NULL;
    pthread_mutex_unlock(&g_lock);

    const char *exception = wasm_runtime_get_exception(instance);
    if (g_stop_requested) {
        result = ATHARV_WASM_STOPPED;
        if (exit_code) *exit_code = 130;
    } else if (exception && strstr(exception, "wasi proc exit")) {
        result = ATHARV_WASM_OK;
        if (exit_code) *exit_code = (int)wasm_runtime_get_wasi_exit_code(instance);
    } else if (exception) {
        result = ATHARV_WASM_TRAP;
        put_error(error, error_capacity, "Runtime error", exception);
        if (exit_code) *exit_code = 134;
    } else {
        result = ATHARV_WASM_OK;
        if (exit_code) *exit_code = 0;
    }

cleanup:
    if (instance) wasm_runtime_deinstantiate(instance);
    if (module) wasm_runtime_unload(module);
    free(image);
    close_if_open(in_copy);
    close_if_open(out_copy);
    close_if_open(err_copy);
    return result;
}

void atharv_wasm_request_stop(void) {
    pthread_mutex_lock(&g_lock);
    g_stop_requested = 1;
    if (g_active_instance) wasm_runtime_terminate(g_active_instance);
    pthread_mutex_unlock(&g_lock);
}

const char *atharv_wasm_runtime_name(void) { return "WAMR (interpreter, WASI)"; }
