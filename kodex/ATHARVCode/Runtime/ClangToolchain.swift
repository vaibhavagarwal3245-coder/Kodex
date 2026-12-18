import Foundation
import UIKit
import WebKit

enum NativeLanguage {
    case c
    case cpp

    var label: String { self == .c ? "C" : "C++" }
    var driver: String { self == .c ? "clang" : "clang++" }
    var standardFlag: String { self == .c ? "-std=gnu17" : "-std=gnu++20" }
    var sourceExtensions: Set<String> { self == .c ? ["c"] : ["cc", "cpp", "cxx"] }
    var runtimeShimName: String { self == .c ? "__atharv_rt.c" : "__atharv_rt.cpp" }
}

struct CompileRequest {
    let language: NativeLanguage
    /// Relative path (inside the virtual work directory) -> file contents.
    let files: [String: String]
    /// Relative paths of the translation units to compile and link.
    let sources: [String]
    let optimization: String
}

struct CompileResult {
    let ok: Bool
    let diagnostics: String
    let wasm: Data?
}

/// Serves files from <app bundle>/Toolchain through the atharv:// scheme (offline, read-only).
@MainActor
final class ToolchainSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: URL? = Bundle.main.resourceURL?.appendingPathComponent("Toolchain", isDirectory: true)
    private var active = Set<ObjectIdentifier>()   // main thread only
    private let chunkSize = 4 * 1024 * 1024

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        guard let url = urlSchemeTask.request.url, let root = root else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let components = url.path.split(separator: "/").map(String.init)
        guard !components.isEmpty, !components.contains(".."), !components.contains(".") else {
            respond(status: 403, task: urlSchemeTask, url: url, body: Data("Forbidden".utf8), mime: "text/plain")
            return
        }
        let fileURL = components.reduce(root) { $0.appendingPathComponent($1) }
        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped) else {
            respond(status: 404, task: urlSchemeTask, url: url, body: Data("Not found".utf8), mime: "text/plain")
            return
        }
        let headers = [
            "Content-Type": ToolchainSchemeHandler.mimeType(for: fileURL.pathExtension),
            "Content-Length": String(data.count),
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store"
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        active.insert(id)
        urlSchemeTask.didReceive(response)
        sendChunk(of: data, from: 0, task: urlSchemeTask, id: id)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(urlSchemeTask as AnyObject))
    }

    private func sendChunk(of data: Data, from offset: Int, task: WKURLSchemeTask, id: ObjectIdentifier) {
        guard active.contains(id) else { return }
        if offset >= data.count {
            active.remove(id)
            task.didFinish()
            return
        }
        let end = min(offset + chunkSize, data.count)
        task.didReceive(data.subdata(in: offset..<end))
        DispatchQueue.main.async { [weak self] in
            self?.sendChunk(of: data, from: end, task: task, id: id)
        }
    }

    private func respond(status: Int, task: WKURLSchemeTask, url: URL, body: Data, mime: String) {
        let headers = ["Content-Type": mime, "Content-Length": String(body.count)]
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
            task.didReceive(body)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.cannotParseResponse))
        }
    }

    static func mimeType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "wasm": return "application/wasm"
        case "html", "htm": return "text/html; charset=utf-8"
        case "json": return "application/json"
        case "css": return "text/css; charset=utf-8"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

@MainActor
private final class ToolchainMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: ClangToolchain?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let line = body["line"] as? String else { return }
        owner?.onLog?(line)
    }
}

/// Offline Clang/LLD (WebAssembly) running in a hidden WKWebView. WebKit's web-content process
/// provides the JIT for the compiler itself; compiled user programs are run later by WAMR
/// (interpreter), so the app never needs a JIT entitlement.
@MainActor
final class ClangToolchain: NSObject, WKNavigationDelegate {
    static let shared = ClangToolchain()

    /// Progress lines from the toolchain host (optional).
    var onLog: ((String) -> Void)?

    private var webView: WKWebView?
    private let schemeHandler = ToolchainSchemeHandler()
    private let messageProxy = ToolchainMessageProxy()
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var idleWork: DispatchWorkItem?

    /// True when host page and compiler resources are present in the app bundle.
    nonisolated static var isBundled: Bool {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Toolchain", isDirectory: true) else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: root.appendingPathComponent("host.html").path)
            && fm.fileExists(atPath: root.appendingPathComponent("clang/gen/bundle.js").path)
    }

    func compile(_ request: CompileRequest) async -> CompileResult {
        idleWork?.cancel()
        defer { scheduleIdleTeardown() }

        var files = request.files
        files[request.language.runtimeShimName] = ClangToolchain.runtimeShim
        // Explicit target matches the YoWASP sysroot (wasm32-wasip1).
        // YoWASP ships the *no-exceptions* build of libc++ / libc++abi
        // (cxa_noexception.cpp.obj). Clang defaults to -fexceptions for C++,
        // which emits calls to __cxa_allocate_exception / __cxa_throw that
        // do not exist in that sysroot. -fno-exceptions / -fno-rtti are
        // therefore required for any C++ program to link.
        var args: [String] = [
            request.language.driver,
            "--target=wasm32-wasip1",
            request.language.standardFlag,
            request.optimization,
            "-Iwork",
            "-o", "work/out.wasm"
        ]
        if request.language == .cpp {
            // YoWASP ships the no-exceptions build of libc++ / libc++abi
            // (cxa_noexception). Emitting exception landing pads would produce
            // undefined __cxa_allocate_exception / __cxa_throw. Disable both
            // exceptions and RTTI so the final wasm links and runs under WAMR.
            args += ["-fno-exceptions", "-fno-rtti"]
        }
        args += request.sources.map { "work/" + $0 }
        args.append("work/" + request.language.runtimeShimName)
        // 8 MiB program stack, memory capped at 512 MiB so a runaway program cannot exhaust the iPad.
        // Explicit C++ runtime libs last so wasm-ld resolves iostream/STL against the matching
        // no-exceptions ABI objects in the YoWASP sysroot (ordering matters for static archives).
        args += ["-Wl,-z,stack-size=8388608", "-Wl,--max-memory=536870912", "-Wl,--initial-memory=33554432"]
        if request.language == .cpp {
            args += ["-lc++", "-lc++abi"]
        }

        var namespaced: [String: String] = [:]
        for (path, contents) in files { namespaced["work/" + path] = contents }
        let payload: [String: Any] = ["args": args, "files": namespaced, "output": "work/out.wasm"]

        do {
            let view = try await ensureWebView()
            let watchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                if !Task.isCancelled { self?.teardown() }
            }
            defer { watchdog.cancel() }
            let raw = try await view.callAsyncJavaScript("return await window.atharvCompile(request);",
                                                         arguments: ["request": payload],
                                                         in: nil, contentWorld: .page)
            guard let dict = raw as? [String: Any] else {
                return CompileResult(ok: false, diagnostics: "The toolchain returned an unexpected result.", wasm: nil)
            }
            let ok = (dict["ok"] as? Bool) ?? false
            let diagnostics = (dict["diagnostics"] as? String) ?? ""
            if ok, let base64 = dict["wasm"] as? String, let data = Data(base64Encoded: base64), !data.isEmpty {
                return CompileResult(ok: true, diagnostics: diagnostics, wasm: data)
            }
            return CompileResult(ok: false, diagnostics: diagnostics.isEmpty ? "Compilation failed." : diagnostics, wasm: nil)
        } catch {
            teardown()
            return CompileResult(ok: false,
                                 diagnostics: "The C/C++ toolchain stopped unexpectedly (\(error.localizedDescription)). It may have run out of memory; try again or simplify the program.",
                                 wasm: nil)
        }
    }

    // MARK: - Web view lifecycle

    private func ensureWebView() async throws -> WKWebView {
        if let existing = webView { return existing }
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: "atharv")
        messageProxy.owner = self
        configuration.userContentController.add(messageProxy, name: "atharv")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        view.navigationDelegate = self
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        attachToWindow(view)
        webView = view

        guard let hostURL = URL(string: "atharv://toolchain/host.html") else { throw URLError(.badURL) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loadContinuation = continuation
            view.load(URLRequest(url: hostURL))
        }
        return view
    }

    private func attachToWindow(_ view: WKWebView) {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        if let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first {
            window.addSubview(view)
        }
    }

    func teardown() {
        idleWork?.cancel()
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = nil
        if let continuation = loadContinuation {
            loadContinuation = nil
            continuation.resume(throwing: URLError(.cancelled))
        }
    }

    /// Frees the compiler's memory (hundreds of MB) when it has been idle for a while.
    private func scheduleIdleTeardown() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.teardown() }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadContinuation?.resume()
        loadContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: error)
        loadContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: error)
        loadContinuation = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        teardown()
    }

    // MARK: - Runtime shim

    /// Compiled into every program so prompts appear before blocking reads: stdout is unbuffered
    /// (a pipe is otherwise fully buffered, which would hide `printf("Name? ")` until exit).
    /// Written as valid C and C++ so the same text works for both drivers.
    static let runtimeShim = """
    #include <stdio.h>
    #ifdef __cplusplus
    extern "C" {
    #endif
    __attribute__((constructor)) static void atharv_console_init(void) {
        setvbuf(stdout, NULL, _IONBF, 0);
    }
    #ifdef __cplusplus
    }
    #endif
    """
}
