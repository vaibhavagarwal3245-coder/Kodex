# What was actually verified

## Verified in the Linux sandbox (executed, passing)
* `python3 tests/test_python_bridge.py` — 21 tests on **real CPython 3.12** driving `PythonBridge.c`
  exactly as Swift will: stdout/stderr split, `input()`/stdin/EOF, unicode, SyntaxError/traceback output,
  exit codes, `os._exit` containment, stdlib imports (incl. sqlite3), project-file I/O, module reload
  between runs, Stop (KeyboardInterrupt) on a busy loop and on blocked `input()`, state isolation,
  wheel install/list/remove, rejection of native/platform wheels, path traversal and non-wheels.
  (iOS uses CPython 3.14; API use is limited to calls present in both.)
* `node tests/test_host_js.mjs` — toolchain host logic against a *mocked* compiler (success, error, load failure).
* `scripts/verify_project.py` — parses the pbxproj and checks references, phases, sources, settings.
  Negative-tested against the earlier mistakes (`PBXBuildPhase`, wrong SQLiteService path, orphan
  sources, dangling IDs, version mismatch).
* Workflow YAML parses; shell scripts pass `bash -n`; `PythonBridge.c` compiles warning-free.

## NOT verified (no tooling here)
* **Swift code was never compiled** (no Swift toolchain). It was written and reviewed by hand.
* `WasmRunner.c` was only syntax-checked against a stub header that mirrors my memory of WAMR's API.
* Xcode project loading, script phase, linking, `Python.xcframework` layout (`build/utils.sh`,
  `install_python`), WAMR iOS CMake build, IPA packaging and structure checks: first run is in CI.
* Clang-WASM inside WKWebView with the custom `atharv://` scheme (memory, speed, module loading).
* Interpreter behaviour of WASI file I/O mapping, Stop of C programs, anything on a real iPad 9th gen.
* Pinned versions and URLs were taken from current release pages; checksums are not pinned yet
  (CI prints them — pin them in `scripts/deps.env`).

## Expected first-run risks (most likely failure points)
1. Xcode script phase / `install_python` signature differences in the 3.14 support package.
2. WAMR CMake options or platform name for iOS.
3. Swift compile errors (strict concurrency, API labels).
4. YoWASP bundle layout (`gen/bundle.js`) or WebKit refusing the custom scheme / large module.
Send the `logs-and-selftest` artifact and the failing step and each is quick to fix.
