ATHARVCode/Toolchain
--------------------
host.html / host.js  – part of the project (offline compiler host, runs in a hidden WKWebView).
clang/               – NOT stored in source control. scripts/fetch_clang_toolchain.sh downloads the
                       pinned @yowasp/clang npm package (LLVM/Clang/LLD built for WebAssembly, with the
                       WASI sysroot incl. libc++) and unpacks package/gen into clang/gen.
