// WasmRunner.h – runs a WASI command module (compiled C/C++) with WAMR's interpreter.
// No JIT/AOT is used, so it works inside the iOS code-signing sandbox.
#ifndef ATHARV_WASM_RUNNER_H
#define ATHARV_WASM_RUNNER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Result codes for atharv_wasm_run.
enum {
    ATHARV_WASM_OK = 0,        ///< program ran; see *exit_code
    ATHARV_WASM_TRAP = 1,      ///< runtime trap/exception; message in `error`; *exit_code = 134
    ATHARV_WASM_STOPPED = 2,   ///< terminated by atharv_wasm_request_stop
    ATHARV_WASM_LOAD_ERROR = 3 ///< runtime init/load/instantiate failure; message in `error`
};

/// Runs `wasm` to completion on the calling thread (blocking).
/// host_dir: project directory exposed to the program (as "/" and ".").
/// stdin_fd/stdout_fd/stderr_fd: host descriptors (typically pipes); they are duplicated
/// internally, the caller keeps ownership of the originals.
/// stack_bytes: interpreter stack size (e.g. 2 MiB).
int atharv_wasm_run(const uint8_t *wasm, size_t wasm_size, const char *host_dir,
                    int stdin_fd, int stdout_fd, int stderr_fd, uint32_t stack_bytes,
                    char *error, size_t error_capacity, int *exit_code);

/// Terminates the program that is currently running (thread-safe, idempotent).
void atharv_wasm_request_stop(void);

/// Version string of the embedded runtime.
const char *atharv_wasm_runtime_name(void);

#ifdef __cplusplus
}
#endif
#endif
