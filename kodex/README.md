# Kodex — Revision 1.6 (offline Python, C and C++)

*Made by Atharv.*

iPad code editor with a **real offline execution engine** for Python, C and C++. The existing UI,
editor, file explorer, project management, SQL/HTML features and app icon are unchanged.

| Language | Engine | How it runs |
|---|---|---|
| Python 3.14 | Embedded CPython (BeeWare/CPython iOS framework) | in-process, own thread, no JIT needed |
| C (gnu17) | Clang 21 → WebAssembly (wasm32-wasip1) | compiled offline in a hidden WKWebView, run by WAMR interpreter |
| C++ (gnu++20) | Clang 21 + libc++ → WebAssembly | same as C |

No UTM, Alpine, server, network or JIT entitlement is used. Run executes the selected file; stdout,
stderr, compiler errors and runtime errors appear in the existing output panel; a console input bar
(Send / EOF) and a Stop button appear while a program runs.

## Status — read this first

**Nothing in this ZIP has been built or run on iOS yet.** It was produced in a Linux sandbox with no
Xcode, no Swift compiler and no network. What was and was not verified is listed in
`VERIFICATION.md`. The GitHub workflow contains a self-test that runs 23 real programs through the
real engines on the iOS Simulator; that run is the first true test. Do not treat C/C++/Python as
working until that job is green (and ideally the self-test is repeated on the iPad).

## Build (GitHub Actions)
Push to `main` or run **Build Kodex 1.6 IPA**. Jobs: `checks` (Linux) then `build` (macOS 15,
Xcode 16.4): fetch pinned dependencies (`scripts/deps.env`) → strict project validation → unsigned
device IPA → IPA structure check → simulator build → self-test → artifacts
`Kodex-unsigned-IPA` and `logs-and-selftest`. Sign the IPA with SideStore as before.

## On-device self-test
Launch with the argument `-ATHARVSelfTest` (simulator/Xcode scheme). Report: `Documents/ATHARV-selftest.json`.

## Using it
* Python: standard library incl. sqlite3. `input()`, `sys.stdin`, files in the project folder work.
  Packages: Settings → Python packages → import a **pure-Python** `.whl` (native wheels are refused).
* C/C++: the selected file is compiled; other same-language files in its folder without `main()` are
  linked in; headers anywhere in the project are available. Settings → optimization -O0/-O1/-O2.
* Files are visible in the Files app (On My iPad → Kodex) and saved on background.

## Limits (by design of iOS / the toolchain)
* Programs run on interpreters: slower than native. Heavy C++ compiles are slow and need RAM
  (iPad 9th gen has 3 GB); the compiler is unloaded after 2 minutes idle.
* C++ exceptions, threads (`std::thread`, pthreads), sockets and `fork/exec/system()` are unsupported.
* Python: no `subprocess`/`os.system`, no native extension packages (numpy etc.) unless built for iOS and
  bundled at build time; no online `pip`.
* A tight loop inside a native Python C function cannot be interrupted by Stop.
* stdout of C/C++ is unbuffered so prompts show before input; very print-heavy programs are slower.
