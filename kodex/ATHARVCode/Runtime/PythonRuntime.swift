import Foundation

/// Box passed through the C bridge as an opaque context pointer.
private final class PythonCallbackBox {
    let console: ConsoleModel
    let input: InputPipe
    init(console: ConsoleModel, input: InputPipe) {
        self.console = console
        self.input = input
    }
}

private let pythonWriteCallback: @convention(c) (Int32, UnsafePointer<CChar>?, Int, UnsafeMutableRawPointer?) -> Void = { _, bytes, length, context in
    guard let bytes = bytes, let context = context, length > 0 else { return }
    let box = Unmanaged<PythonCallbackBox>.fromOpaque(context).takeUnretainedValue()
    let data = Data(bytes: bytes, count: length)
    box.console.append(String(decoding: data, as: UTF8.self))
}

private let pythonReadCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, UnsafeMutableRawPointer?) -> Int = { buffer, capacity, context in
    guard let buffer = buffer, let context = context else { return -1 }
    let box = Unmanaged<PythonCallbackBox>.fromOpaque(context).takeUnretainedValue()
    while true {
        let count = read(box.input.readFD, buffer, capacity)
        if count >= 0 { return count }
        if errno == EINTR { continue }
        return -1
    }
}

/// Embedded CPython (BeeWare/CPython iOS framework). Runs in-process on a dedicated thread.
final class PythonRuntime {
    static let shared = PythonRuntime()

    private let initLock = NSLock()
    private var ready = false
    private var initError: String?

    static var sitePackagesURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("ATHARVPackages/site-packages", isDirectory: true)
    }

    /// Returns nil on success, otherwise a user-readable error. Call off the main thread.
    func ensureInitialized() -> String? {
        initLock.lock()
        defer { initLock.unlock() }
        if ready { return nil }
        if let initError = initError { return initError }
        guard let resources = Bundle.main.resourcePath else {
            initError = "App resources not found."
            return initError
        }
        let home = resources + "/python"
        let appPath = resources + "/app"
        guard FileManager.default.fileExists(atPath: home + "/lib") else {
            initError = "The Python standard library is not bundled in this build (expected \(home))."
            return initError
        }
        let site = PythonRuntime.sitePackagesURL.path
        try? FileManager.default.createDirectory(atPath: site, withIntermediateDirectories: true)
        setenv("ATHARV_SITE_PACKAGES", site, 1)

        var errorBuffer = [CChar](repeating: 0, count: 1024)
        let status = atharv_py_initialize(home, appPath + ":" + site, &errorBuffer, errorBuffer.count)
        if status != 0 {
            initError = "Python failed to start: " + String(cString: errorBuffer)
            return initError
        }
        ready = true
        return nil
    }

    var versionString: String {
        String(cString: atharv_py_version())
    }

    /// Runs a script. Returns the process-style exit code, or -1 if Python itself failed.
    func run(script: URL, workingDirectory: URL, console: ConsoleModel, input: InputPipe) async -> Int32 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            let thread = Thread {
                if let error = self.ensureInitialized() {
                    console.append("\(error)\n")
                    continuation.resume(returning: -1)
                    return
                }
                let box = PythonCallbackBox(console: console, input: input)
                let context = Unmanaged.passRetained(box).toOpaque()
                var errorBuffer = [CChar](repeating: 0, count: 1024)
                let code = atharv_py_run_file(script.path, workingDirectory.path,
                                              pythonWriteCallback, pythonReadCallback, context,
                                              &errorBuffer, errorBuffer.count)
                Unmanaged<PythonCallbackBox>.fromOpaque(context).release()
                if code < 0 {
                    console.append("Python runtime error: \(String(cString: errorBuffer))\n")
                }
                continuation.resume(returning: code)
            }
            thread.name = "ATHARV-Python"
            thread.stackSize = 16 * 1024 * 1024   // deep recursion needs more than the 512 KB default
            thread.start()
        }
    }

    /// Raises KeyboardInterrupt in the running script.
    func interrupt() {
        atharv_py_interrupt()
    }

    /// Calls a package-management function in atharv_runner and returns its JSON result.
    func callRunner(_ function: String, json: String) async -> [String: Any] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if let error = self.ensureInitialized() {
                    continuation.resume(returning: ["ok": false, "message": error])
                    return
                }
                var output = [CChar](repeating: 0, count: 131_072)
                _ = atharv_py_call(function, json, &output, output.count)
                let text = String(cString: output)
                if let data = text.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    continuation.resume(returning: object)
                } else {
                    continuation.resume(returning: ["ok": false, "message": text])
                }
            }
        }
    }

    func installWheel(at url: URL) async -> (ok: Bool, message: String) {
        let payload = (try? JSONSerialization.data(withJSONObject: ["path": url.path])) ?? Data()
        let result = await callRunner("install_wheel", json: String(decoding: payload, as: UTF8.self))
        return ((result["ok"] as? Bool) ?? false, (result["message"] as? String) ?? "Unknown result")
    }

    func removePackage(named name: String) async -> (ok: Bool, message: String) {
        let payload = (try? JSONSerialization.data(withJSONObject: ["name": name])) ?? Data()
        let result = await callRunner("remove_package", json: String(decoding: payload, as: UTF8.self))
        return ((result["ok"] as? Bool) ?? false, (result["message"] as? String) ?? "Unknown result")
    }

    func installedPackages() async -> [(name: String, version: String)] {
        let result = await callRunner("list_packages", json: "")
        let list = (result["packages"] as? [[String: Any]]) ?? []
        return list.map { (($0["name"] as? String) ?? "?", ($0["version"] as? String) ?? "") }
    }
}
