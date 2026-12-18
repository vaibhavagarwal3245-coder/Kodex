"""ATHARV CODE – Python runner.

This module runs *inside* the embedded CPython interpreter. It is imported by the
native bridge (PythonBridge.c) and provides:

  * run_file(path, cwd)         – execute a user script with console I/O
  * list_packages / install_wheel / remove_package – offline package management

Console I/O goes through the built-in C module ``_atharv`` (write / read), which
is wired to the app's output panel and stdin pipe. Nothing here simulates
execution: user code is compiled and executed by CPython.
"""

import builtins
import codecs
import io
import json
import os
import re
import sys
import traceback
import zipfile

import _atharv

_THIS_FILE = os.path.abspath(__file__)

HINT_PACKAGES = (
    "Hint: only the Python standard library and pure-Python packages are available. "
    "Import a pure-Python wheel (.whl) from Settings > Python packages."
)


# --------------------------------------------------------------------------- #
# Console streams
# --------------------------------------------------------------------------- #
class _ConsoleOut(io.TextIOBase):
    """Text stream that forwards writes to the native console."""

    encoding = "utf-8"
    errors = "replace"

    def __init__(self, stream_id):
        super().__init__()
        self._stream_id = stream_id

    def writable(self):
        return True

    def write(self, text):
        if not isinstance(text, str):
            raise TypeError("write() argument must be str, not %s" % type(text).__name__)
        if text:
            _atharv.write(self._stream_id, text)
        return len(text)

    def flush(self):
        pass

    def isatty(self):
        return False


class _ConsoleIn(io.TextIOBase):
    """Text stream that reads lines typed in the console."""

    encoding = "utf-8"
    errors = "replace"

    def __init__(self):
        super().__init__()
        self._decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self._buffer = ""
        self._eof = False

    def readable(self):
        return True

    def isatty(self):
        return False

    def _fill(self):
        if self._eof:
            return False
        chunk = _atharv.read(4096)
        if not chunk:
            self._buffer += self._decoder.decode(b"", True)
            self._eof = True
            return False
        self._buffer += self._decoder.decode(chunk)
        return True

    def readline(self, size=-1):
        while "\n" not in self._buffer:
            if size is not None and size >= 0 and len(self._buffer) >= size:
                break
            if not self._fill():
                break
        index = self._buffer.find("\n")
        end = len(self._buffer) if index < 0 else index + 1
        if size is not None and size >= 0:
            end = min(end, size)
        line, self._buffer = self._buffer[:end], self._buffer[end:]
        return line

    def read(self, size=-1):
        if size is None or size < 0:
            while self._fill():
                pass
            data, self._buffer = self._buffer, ""
            return data
        while len(self._buffer) < size and self._fill():
            pass
        data, self._buffer = self._buffer[:size], self._buffer[size:]
        return data

    def __iter__(self):
        return self

    def __next__(self):
        line = self.readline()
        if not line:
            raise StopIteration
        return line


# --------------------------------------------------------------------------- #
# Running a script
# --------------------------------------------------------------------------- #
def _exit_code(exc):
    code = exc.code
    if code is None:
        return 0
    if isinstance(code, int):
        return code & 0xFF if code < 0 else code
    sys.stderr.write(str(code) + "\n")
    return 1


def _display_name(path, cwd):
    try:
        rel = os.path.relpath(path, cwd)
        if not rel.startswith(".."):
            return rel
    except ValueError:
        pass
    return path


def _strip_runner_frames(tb):
    while tb is not None and os.path.abspath(tb.tb_frame.f_code.co_filename) == _THIS_FILE:
        tb = tb.tb_next
    return tb


def _print_exception(exc):
    tb = _strip_runner_frames(exc.__traceback__)
    traceback.print_exception(type(exc), exc, tb)
    if isinstance(exc, ModuleNotFoundError):
        sys.stderr.write(HINT_PACKAGES + "\n")


def run_file(path, cwd):
    """Execute *path* as ``__main__``. Returns a process-style exit code."""
    out = _ConsoleOut(1)
    err = _ConsoleOut(2)
    inp = _ConsoleIn()

    saved_streams = (sys.stdout, sys.stderr, sys.stdin)
    saved_argv = list(getattr(sys, "argv", []))
    saved_path = list(sys.path)
    saved_cwd = os.getcwd()
    saved_os_exit = os.__dict__.get("_exit")
    modules_before = set(sys.modules)
    exit_code = 0

    sys.stdout, sys.stderr, sys.stdin = out, err, inp
    try:
        os.chdir(cwd)
        script_dir = os.path.dirname(os.path.abspath(path))
        for entry in (script_dir, cwd):
            if entry not in sys.path:
                sys.path.insert(0, entry)
        site_dir = os.environ.get("ATHARV_SITE_PACKAGES")
        if site_dir and os.path.isdir(site_dir) and site_dir not in sys.path:
            sys.path.append(site_dir)
        sys.argv = [_display_name(path, cwd)]
        import importlib
        importlib.invalidate_caches()

        def _blocked_exit(status=0):
            raise SystemExit(status)

        os._exit = _blocked_exit

        with open(path, "rb") as handle:
            source = handle.read()
        code = compile(source, _display_name(path, cwd), "exec")
        namespace = {
            "__name__": "__main__",
            "__file__": path,
            "__builtins__": builtins,
            "__doc__": None,
        }
        exec(code, namespace)
    except SystemExit as exc:
        exit_code = _exit_code(exc)
    except KeyboardInterrupt:
        sys.stderr.write("\nKeyboardInterrupt: program stopped.\n")
        exit_code = 130
    except SyntaxError as exc:
        traceback.print_exception(type(exc), exc, None)
        exit_code = 1
    except BaseException as exc:  # noqa: BLE001 - user code may raise anything
        _print_exception(exc)
        exit_code = 1
    finally:
        try:
            sys.stdout.flush()
            sys.stderr.flush()
        except Exception:
            pass
        sys.stdout, sys.stderr, sys.stdin = saved_streams
        sys.argv = saved_argv
        sys.path[:] = saved_path
        if saved_os_exit is not None:
            os._exit = saved_os_exit
        try:
            os.chdir(saved_cwd)
        except OSError:
            pass
        _forget_project_modules(modules_before, cwd)
    return exit_code


def _forget_project_modules(before, cwd):
    """Drop modules imported from the project so edits are picked up next run."""
    root = os.path.abspath(cwd)
    for name in list(sys.modules):
        if name in before:
            continue
        module = sys.modules.get(name)
        location = getattr(module, "__file__", None)
        if location and os.path.abspath(location).startswith(root + os.sep):
            sys.modules.pop(name, None)


# --------------------------------------------------------------------------- #
# Offline package management (pure-Python wheels only)
# --------------------------------------------------------------------------- #
_NATIVE_SUFFIXES = (".so", ".dylib", ".pyd", ".dll", ".a")


def _site_dir():
    path = os.environ.get("ATHARV_SITE_PACKAGES")
    if not path:
        raise RuntimeError("ATHARV_SITE_PACKAGES is not configured")
    os.makedirs(path, exist_ok=True)
    return path


def _parse_headers(text):
    headers = {}
    for line in text.splitlines():
        if not line.strip():
            break
        if ":" in line and not line.startswith((" ", "\t")):
            key, value = line.split(":", 1)
            headers.setdefault(key.strip(), []).append(value.strip())
    return headers


def _normalize(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def _safe_member(name):
    if name.startswith("/") or "\\" in name:
        return False
    return ".." not in name.split("/")


def list_packages(_argument=""):
    site = _site_dir()
    packages = []
    for entry in sorted(os.listdir(site)):
        if not entry.endswith(".dist-info"):
            continue
        meta = os.path.join(site, entry, "METADATA")
        name, version = entry[: -len(".dist-info")], ""
        try:
            with open(meta, encoding="utf-8", errors="replace") as handle:
                headers = _parse_headers(handle.read())
            name = headers.get("Name", [name])[0]
            version = headers.get("Version", [""])[0]
        except OSError:
            pass
        packages.append({"name": name, "version": version, "dist_info": entry})
    return json.dumps({"ok": True, "packages": packages})


def install_wheel(argument):
    """Install a pure-Python wheel. *argument* is JSON: {"path": "/x/y.whl"}."""
    try:
        path = json.loads(argument)["path"]
        site = _site_dir()
        if not zipfile.is_zipfile(path):
            return json.dumps({"ok": False, "message": "Not a valid wheel/zip file."})
        with zipfile.ZipFile(path) as wheel:
            names = wheel.namelist()
            for member in names:
                if not _safe_member(member):
                    return json.dumps({"ok": False, "message": "Unsafe path in archive: " + member})
            native = [n for n in names if n.lower().endswith(_NATIVE_SUFFIXES)]
            if native:
                return json.dumps({
                    "ok": False,
                    "message": (
                        "This wheel contains native code (%s). iOS cannot load compiled "
                        "extensions that were built for another platform, so only pure-Python "
                        "wheels can be imported." % native[0]
                    ),
                })
            dist_infos = sorted({n.split("/")[0] for n in names if n.split("/")[0].endswith(".dist-info")})
            if not dist_infos:
                return json.dumps({"ok": False, "message": "Missing .dist-info metadata: not a wheel."})
            dist_info = dist_infos[0]
            wheel_meta = _parse_headers(wheel.read(dist_info + "/WHEEL").decode("utf-8", "replace"))
            if wheel_meta.get("Root-Is-Purelib", ["true"])[0].lower() != "true":
                return json.dumps({"ok": False, "message": "Wheel is not pure-Python (Root-Is-Purelib: false)."})
            for tag in wheel_meta.get("Tag", []):
                if not tag.endswith("-any"):
                    return json.dumps({"ok": False, "message": "Wheel is platform specific (%s)." % tag})
            meta = _parse_headers(wheel.read(dist_info + "/METADATA").decode("utf-8", "replace"))
            data_prefix = dist_info[: -len(".dist-info")] + ".data/"
            written = 0
            for member in names:
                if member.endswith("/"):
                    continue
                target = member
                if member.startswith(data_prefix):
                    rest = member[len(data_prefix):]
                    kind, _, tail = rest.partition("/")
                    if kind in ("purelib", "platlib") and tail:
                        target = tail
                    else:
                        continue
                destination = os.path.join(site, *target.split("/"))
                os.makedirs(os.path.dirname(destination), exist_ok=True)
                with wheel.open(member) as source, open(destination, "wb") as sink:
                    sink.write(source.read())
                written += 1
        requires = []
        for requirement in meta.get("Requires-Dist", []):
            if "extra ==" in requirement:
                continue
            requires.append(requirement.split(";")[0].strip())
        name = meta.get("Name", ["package"])[0]
        version = meta.get("Version", [""])[0]
        message = "Installed %s %s (%d files)." % (name, version, written)
        if requires:
            message += " It depends on: %s. Import those wheels as well." % ", ".join(requires)
        import importlib
        importlib.invalidate_caches()
        return json.dumps({"ok": True, "message": message, "name": name, "version": version, "requires": requires})
    except Exception as exc:  # noqa: BLE001
        return json.dumps({"ok": False, "message": "Install failed: %s: %s" % (type(exc).__name__, exc)})


def remove_package(argument):
    """Remove an installed package using its RECORD. *argument*: {"name": "..."}."""
    try:
        wanted = _normalize(json.loads(argument)["name"])
        site = _site_dir()
        for entry in os.listdir(site):
            if not entry.endswith(".dist-info"):
                continue
            meta_path = os.path.join(site, entry, "METADATA")
            name = entry[: -len(".dist-info")]
            try:
                with open(meta_path, encoding="utf-8", errors="replace") as handle:
                    name = _parse_headers(handle.read()).get("Name", [name])[0]
            except OSError:
                pass
            if _normalize(name) != wanted:
                continue
            record = os.path.join(site, entry, "RECORD")
            removed = 0
            if os.path.exists(record):
                with open(record, encoding="utf-8", errors="replace") as handle:
                    for line in handle:
                        relative = line.split(",", 1)[0].strip()
                        if not relative or not _safe_member(relative):
                            continue
                        target = os.path.join(site, *relative.split("/"))
                        if os.path.isfile(target):
                            os.remove(target)
                            removed += 1
            import shutil
            shutil.rmtree(os.path.join(site, entry), ignore_errors=True)
            _prune_empty_dirs(site)
            return json.dumps({"ok": True, "message": "Removed %s (%d files)." % (name, removed)})
        return json.dumps({"ok": False, "message": "Package not found: " + wanted})
    except Exception as exc:  # noqa: BLE001
        return json.dumps({"ok": False, "message": "Remove failed: %s: %s" % (type(exc).__name__, exc)})


def _prune_empty_dirs(root):
    for current, dirs, files in os.walk(root, topdown=False):
        if current != root and not dirs and not files:
            try:
                os.rmdir(current)
            except OSError:
                pass


def runtime_info(_argument=""):
    return json.dumps({
        "ok": True,
        "version": sys.version,
        "platform": sys.platform,
        "executable": sys.executable,
        "prefix": sys.prefix,
    })
