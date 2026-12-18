// PythonBridge.c – embeds CPython and routes console I/O to the host application.
#define PY_SSIZE_T_CLEAN
#if defined(__APPLE__)
#include <Python/Python.h>
#else
#include <Python.h>
#endif
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "PythonBridge.h"

static pthread_mutex_t g_state_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_initialized = 0;
static int g_init_failed = 0;
static char g_version[160] = "";

// Active run state (one script at a time; ExecutionService serialises runs).
static atharv_py_write_cb g_write_cb = NULL;
static atharv_py_read_cb g_read_cb = NULL;
static void *g_cb_context = NULL;
static volatile unsigned long g_run_thread_id = 0;
static volatile int g_running = 0;

static void set_error(char *error, size_t capacity, const char *message) {
    if (error && capacity > 0) {
        snprintf(error, capacity, "%s", message ? message : "unknown error");
    }
}

/// Convert the currently raised Python exception into text and clear it.
static void take_python_error(char *error, size_t capacity, const char *prefix) {
    PyObject *exception = PyErr_GetRaisedException();
    if (!exception) {
        set_error(error, capacity, prefix);
        return;
    }
    PyObject *text = PyObject_Str(exception);
    const char *utf8 = text ? PyUnicode_AsUTF8(text) : NULL;
    if (error && capacity > 0) {
        snprintf(error, capacity, "%s: %s", prefix, utf8 ? utf8 : "(unprintable error)");
    }
    PyErr_Clear();
    Py_XDECREF(text);
    Py_DECREF(exception);
}

// ---- built-in module `_atharv` ------------------------------------------------

static PyObject *atharv_module_write(PyObject *self, PyObject *args) {
    (void)self;
    int stream = 1;
    PyObject *object = NULL;
    if (!PyArg_ParseTuple(args, "iO", &stream, &object)) return NULL;
    if (!PyUnicode_Check(object)) {
        PyErr_SetString(PyExc_TypeError, "write() expects str");
        return NULL;
    }
    Py_ssize_t length = 0;
    const char *utf8 = PyUnicode_AsUTF8AndSize(object, &length);
    PyObject *encoded = NULL;
    if (!utf8) {
        // Lone surrogates etc.: re-encode leniently instead of failing the program.
        PyErr_Clear();
        encoded = PyUnicode_AsEncodedString(object, "utf-8", "replace");
        if (!encoded) return NULL;
        utf8 = PyBytes_AsString(encoded);
        length = PyBytes_Size(encoded);
    }
    if (g_write_cb && length > 0) {
        g_write_cb(stream, utf8, (size_t)length, g_cb_context);
    }
    Py_XDECREF(encoded);
    Py_RETURN_NONE;
}

static PyObject *atharv_module_read(PyObject *self, PyObject *args) {
    (void)self;
    Py_ssize_t wanted = 4096;
    if (!PyArg_ParseTuple(args, "|n", &wanted)) return NULL;
    if (wanted < 1) wanted = 1;
    if (wanted > 65536) wanted = 65536;
    char *buffer = (char *)malloc((size_t)wanted);
    if (!buffer) return PyErr_NoMemory();
    long count = 0;
    atharv_py_read_cb callback = g_read_cb;
    void *context = g_cb_context;
    if (callback) {
        Py_BEGIN_ALLOW_THREADS
        count = callback(buffer, (size_t)wanted, context);
        Py_END_ALLOW_THREADS
    }
    PyObject *result = PyBytes_FromStringAndSize(buffer, count > 0 ? (Py_ssize_t)count : 0);
    free(buffer);
    return result;
}

static PyMethodDef atharv_methods[] = {
    {"write", atharv_module_write, METH_VARARGS, "write(stream, text): send text to the console"},
    {"read", atharv_module_read, METH_VARARGS, "read(n): block for console input bytes; b'' means EOF"},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef atharv_moduledef = {
    PyModuleDef_HEAD_INIT, "_atharv", "ATHARV CODE console bridge", -1, atharv_methods,
    NULL, NULL, NULL, NULL,
};

static PyObject *PyInit__atharv(void) { return PyModule_Create(&atharv_moduledef); }

// ---- public API -----------------------------------------------------------------

int atharv_py_initialize(const char *python_home, const char *extra_paths,
                         char *error, size_t error_capacity) {
    pthread_mutex_lock(&g_state_lock);
    if (g_initialized) {
        pthread_mutex_unlock(&g_state_lock);
        return 0;
    }
    if (g_init_failed) {
        pthread_mutex_unlock(&g_state_lock);
        set_error(error, error_capacity, "Python failed to initialise earlier in this session; restart the app.");
        return -1;
    }

    if (extra_paths && *extra_paths) setenv("PYTHONPATH", extra_paths, 1);
    setenv("PYTHONDONTWRITEBYTECODE", "1", 1);

    if (PyImport_AppendInittab("_atharv", PyInit__atharv) == -1) {
        g_init_failed = 1;
        pthread_mutex_unlock(&g_state_lock);
        set_error(error, error_capacity, "Could not register the _atharv console module.");
        return -1;
    }

    PyPreConfig preconfig;
    PyPreConfig_InitPythonConfig(&preconfig);
    preconfig.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) {
        g_init_failed = 1;
        pthread_mutex_unlock(&g_state_lock);
        set_error(error, error_capacity, status.err_msg ? status.err_msg : "Py_PreInitialize failed");
        return -1;
    }

    PyConfig config;
    PyConfig_InitPythonConfig(&config);
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 0;
    config.parse_argv = 0;
    config.user_site_directory = 0;
#if defined(__APPLE__) && PY_VERSION_HEX >= 0x030D0000
    config.use_system_logger = 0; // we install our own sys.stdout/stderr
#endif
    if (python_home && *python_home) {
        status = PyConfig_SetBytesString(&config, &config.home, python_home);
        if (PyStatus_Exception(status)) goto config_failed;
    }
    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        g_init_failed = 1;
        pthread_mutex_unlock(&g_state_lock);
        char message[512];
        snprintf(message, sizeof message, "Py_InitializeFromConfig failed: %s",
                 status.err_msg ? status.err_msg : "unknown");
        set_error(error, error_capacity, message);
        return -1;
    }

    snprintf(g_version, sizeof g_version, "%s", Py_GetVersion());
    // Release the GIL acquired by initialisation; every API call re-acquires it.
    PyEval_SaveThread();
    g_initialized = 1;
    pthread_mutex_unlock(&g_state_lock);
    return 0;

config_failed:
    PyConfig_Clear(&config);
    g_init_failed = 1;
    pthread_mutex_unlock(&g_state_lock);
    set_error(error, error_capacity, status.err_msg ? status.err_msg : "PyConfig_SetBytesString failed");
    return -1;
}

int atharv_py_run_file(const char *script_path, const char *working_directory,
                       atharv_py_write_cb write_cb, atharv_py_read_cb read_cb, void *context,
                       char *error, size_t error_capacity) {
    if (!g_initialized) {
        set_error(error, error_capacity, "Python is not initialised.");
        return -1;
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    g_write_cb = write_cb;
    g_read_cb = read_cb;
    g_cb_context = context;
    g_run_thread_id = PyThread_get_thread_ident();
    g_running = 1;

    int result = -1;
    PyObject *runner = PyImport_ImportModule("atharv_runner");
    if (!runner) {
        take_python_error(error, error_capacity, "Cannot import atharv_runner (is the app/ folder in PYTHONPATH?)");
    } else {
        PyObject *value = PyObject_CallMethod(runner, "run_file", "ss", script_path, working_directory);
        if (!value) {
            take_python_error(error, error_capacity, "Runner failed");
        } else {
            long code = PyLong_AsLong(value);
            if (code == -1 && PyErr_Occurred()) {
                take_python_error(error, error_capacity, "Runner returned an invalid exit code");
            } else {
                result = (int)code;
            }
            Py_DECREF(value);
        }
        Py_DECREF(runner);
    }

    g_running = 0;
    g_run_thread_id = 0;
    g_write_cb = NULL;
    g_read_cb = NULL;
    g_cb_context = NULL;
    PyGILState_Release(gil);
    return result;
}

int atharv_py_call(const char *function_name, const char *json_argument,
                   char *output, size_t output_capacity) {
    if (!g_initialized) {
        set_error(output, output_capacity, "{\"ok\":false,\"message\":\"Python is not initialised.\"}");
        return -1;
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    int status = -1;
    PyObject *runner = PyImport_ImportModule("atharv_runner");
    if (runner) {
        PyObject *value = PyObject_CallMethod(runner, function_name, "s", json_argument ? json_argument : "");
        if (value) {
            const char *utf8 = PyUnicode_Check(value) ? PyUnicode_AsUTF8(value) : NULL;
            if (utf8) {
                set_error(output, output_capacity, utf8);
                status = 0;
            } else {
                PyErr_Clear();
                set_error(output, output_capacity, "{\"ok\":false,\"message\":\"Runner returned a non-string.\"}");
            }
            Py_DECREF(value);
        } else {
            char message[400];
            take_python_error(message, sizeof message, "Runner call failed");
            snprintf(output, output_capacity, "{\"ok\":false,\"message\":\"%.350s\"}", message);
        }
        Py_DECREF(runner);
    } else {
        char message[400];
        take_python_error(message, sizeof message, "Cannot import atharv_runner");
        snprintf(output, output_capacity, "{\"ok\":false,\"message\":\"%.350s\"}", message);
    }
    PyGILState_Release(gil);
    return status;
}

void atharv_py_interrupt(void) {
    if (!g_initialized || !g_running) return;
    PyGILState_STATE gil = PyGILState_Ensure();
    unsigned long thread_id = g_run_thread_id;
    if (g_running && thread_id != 0) {
        PyThreadState_SetAsyncExc(thread_id, PyExc_KeyboardInterrupt);
    }
    PyGILState_Release(gil);
}

const char *atharv_py_version(void) { return g_version; }
