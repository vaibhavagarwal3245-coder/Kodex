# Runtime architecture

**Why WebAssembly for C/C++:** unsigned native code cannot be loaded at run time on a SideStore-signed app
(no JIT, no dlopen of unsigned code). Clang therefore compiles to WebAssembly, which is *interpreted*.
* Compile: `ClangToolchain.swift` hosts `Toolchain/host.js` in a hidden WKWebView (WebKit's own process has
  the JIT, so Clang runs at reasonable speed). Resources load from the bundle via `atharv://` (offline).
* Run: `WasmRunner.c` (WAMR fast interpreter, WASI) on a background thread; stdin/stdout/stderr are pipes.
* Python: `PythonBridge.c` + `app/atharv_runner.py`; console I/O via built-in module `_atharv`.
* Orchestration: `ExecutionService.swift`; UI in `ContentView.swift`; tests in `SelfTest.swift`.

**Pinned dependencies:** `scripts/deps.env`. **Project check:** `scripts/verify_project.py`.
**Adding Python packages:** pure-Python wheels via Settings. Native packages need iOS builds
(BeeWare mobile-forge) bundled at build time — not included.
