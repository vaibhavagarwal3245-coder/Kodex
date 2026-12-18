// PythonBridge.h – thin C interface between Swift and the embedded CPython.
// Pure C types only, so it can be exposed through the Swift bridging header
// without importing Python.h into Swift.
#ifndef ATHARV_PYTHON_BRIDGE_H
#define ATHARV_PYTHON_BRIDGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Called (on the interpreter thread) for every chunk of program output.
/// stream: 1 = stdout, 2 = stderr. `utf8` is not NUL-terminated.
typedef void (*atharv_py_write_cb)(int stream, const char *utf8, size_t length, void *context);

/// Called (on the interpreter thread, GIL released) when the program reads stdin.
/// Must block until data is available. Return bytes stored (>0), 0 for EOF, <0 for error/stop.
typedef long (*atharv_py_read_cb)(char *buffer, size_t capacity, void *context);

/// Initialise the interpreter once. `python_home` may be NULL (use defaults, e.g. in tests).
/// `extra_paths` is a ':'-separated list that is added to PYTHONPATH (runner module, packages).
/// Returns 0 on success; otherwise fills `error`.
int atharv_py_initialize(const char *python_home, const char *extra_paths,
                         char *error, size_t error_capacity);

/// Run a script as __main__. Blocks until it finishes. Returns the program exit code
/// (>= 0) or -1 if the interpreter itself failed (see `error`).
int atharv_py_run_file(const char *script_path, const char *working_directory,
                       atharv_py_write_cb write_cb, atharv_py_read_cb read_cb, void *context,
                       char *error, size_t error_capacity);

/// Call atharv_runner.<function_name>(json_argument) -> str. Returns 0 on success.
int atharv_py_call(const char *function_name, const char *json_argument,
                   char *output, size_t output_capacity);

/// Ask the running script to stop (raises KeyboardInterrupt in its thread). Thread-safe.
void atharv_py_interrupt(void);

/// Interpreter version string (e.g. "3.14.10 ..."), or "" before initialisation.
const char *atharv_py_version(void);

#ifdef __cplusplus
}
#endif
#endif
