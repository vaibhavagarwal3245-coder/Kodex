import Foundation
import SwiftUI

/// Dispatches "Run" to the real engines: CPython (embedded) for .py and Clang→WebAssembly→WAMR for C/C++.
/// SQL and HTML keep their existing handlers in ContentView.
@MainActor
final class ExecutionService: ObservableObject {
    enum Kind {
        case python
        case native(NativeLanguage)
    }

    @Published private(set) var isRunning = false

    private var input: InputPipe?
    private var activeConsole: ConsoleModel?
    private var activeKind: Kind?
    /// Fresh for every `execute`. Stop and delayed messages only affect the matching run.
    private var runID = UUID()
    private var stopRequested = false
    private var stopMessageTask: Task<Void, Never>?
    private var wasmRunner: WasmProgramRunner?

    // MARK: - Classification

    static func kind(for url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "py": return .python
        case "c": return .native(.c)
        case "cc", "cpp", "cxx": return .native(.cpp)
        default: return nil
        }
    }

    static func isHeader(_ url: URL) -> Bool {
        ["h", "hh", "hpp", "hxx"].contains(url.pathExtension.lowercased())
    }

    // MARK: - Interaction

    /// Fire-and-forget entry point used by the Run button.
    func run(file: URL, projectURL: URL, console: ConsoleModel) {
        Task { _ = await execute(file: file, projectURL: projectURL, console: console) }
    }

    func sendInput(_ line: String) {
        guard isRunning, let input = input else { return }
        activeConsole?.append(line + "\n")      // echo, like a terminal
        input.send(line + "\n")
    }

    func sendEOF() {
        guard isRunning else { return }
        activeConsole?.append("^D\n")
        input?.closeInput()
    }

    func stop() {
        guard isRunning else { return }
        stopRequested = true
        switch activeKind {
        case .some(.python):
            PythonRuntime.shared.interrupt()
            input?.closeInput()
        case .some(.native):
            wasmRunner?.stop(input: input)
            input?.closeInput()
        case .none:
            break
        }
        // Delayed message is scoped to this run only; a later execute invalidates it.
        let console = activeConsole
        let expectedID = runID
        stopMessageTask?.cancel()
        stopMessageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self = self else { return }
            // Only the still-active run that was stopped may emit the message.
            guard self.isRunning, self.stopRequested, self.runID == expectedID else { return }
            console?.append("\n[Still stopping… the program is not responding to Stop. A tight loop inside a native library cannot be interrupted; restart the app if it never finishes.]\n")
        }
    }

    // MARK: - Execution

    /// Runs `file` and returns its exit code (-1 when it could not be started).
    /// `inputLines` are pre-loaded into stdin and followed by EOF (used by the self-test).
    func execute(file: URL, projectURL: URL, console: ConsoleModel, inputLines: [String]? = nil) async -> Int32 {
        guard !isRunning else {
            console.append("A program is already running. Press Stop first.\n")
            return -1
        }
        if ExecutionService.isHeader(file) {
            console.append("$ \(file.lastPathComponent)\nHeader files cannot be run. Select a .c, .cpp or .py file.\n")
            return -1
        }
        guard let kind = ExecutionService.kind(for: file) else {
            console.append("RUN FAILED: no execution engine for .\(file.pathExtension) files.\n")
            return -1
        }
        guard let pipe = InputPipe() else {
            console.append("RUN FAILED: could not create the input pipe.\n")
            return -1
        }

        // Fresh lifecycle for this run: new ID, clear any prior stop state / delayed message.
        let thisRun = UUID()
        runID = thisRun
        stopRequested = false
        stopMessageTask?.cancel()
        stopMessageTask = nil
        isRunning = true
        input = pipe
        activeConsole = console
        activeKind = kind
        let started = Date()
        console.append("$ Run \(file.lastPathComponent)\n")

        if let lines = inputLines {
            for line in lines { pipe.send(line + "\n") }
            pipe.closeInput()
        }

        var code: Int32 = -1
        switch kind {
        case .python:
            code = await PythonRuntime.shared.run(script: file, workingDirectory: projectURL,
                                                  console: console, input: pipe)
        case .native(let language):
            code = await runNative(language: language, file: file, projectURL: projectURL,
                                   console: console, pipe: pipe, runID: thisRun)
        }

        // Only clear state if we are still the active run (a concurrent stop/teardown is fine).
        if runID == thisRun {
            pipe.closeAll()
            input = nil
            wasmRunner = nil
            activeKind = nil
            activeConsole = nil
            stopMessageTask?.cancel()
            stopMessageTask = nil
            isRunning = false
            stopRequested = false
        }
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(started))
        console.append("\n[Process finished with exit code \(code) • \(elapsed)s]\n")
        return code
    }

    private func runNative(language: NativeLanguage, file: URL, projectURL: URL,
                           console: ConsoleModel, pipe: InputPipe, runID expectedID: UUID) async -> Int32 {
        guard ClangToolchain.isBundled else {
            console.append("RUN FAILED: the C/C++ compiler toolchain is not bundled in this build.\n")
            return 127
        }
        let gathered = ExecutionService.gatherSources(projectURL: projectURL, selected: file, language: language)
        if let problem = gathered.problem {
            console.append("RUN FAILED: \(problem)\n")
            return -1
        }
        let optimization = UserDefaults.standard.string(forKey: "atharv.optimization") ?? "-O1"
        console.append("Compiling \(gathered.sources.joined(separator: ", ")) as \(language.label) (offline Clang)…\n")

        let result = await ClangToolchain.shared.compile(
            CompileRequest(language: language, files: gathered.files, sources: gathered.sources, optimization: optimization))
        // Cancellation must only apply to this run. A prior Stop must not cancel a later compile.
        if stopRequested && runID == expectedID {
            console.append("[Cancelled]\n")
            return 130
        }
        let cleaned = result.diagnostics.replacingOccurrences(of: "work/", with: "")
        guard result.ok, let wasm = result.wasm else {
            console.append(cleaned.isEmpty ? "" : cleaned + (cleaned.hasSuffix("\n") ? "" : "\n"))
            console.append("Compilation failed.\n")
            return 1
        }
        if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            console.append(cleaned + (cleaned.hasSuffix("\n") ? "" : "\n"))
        }
        // If Stop arrived during compile for this run, do not start WAMR.
        if stopRequested && runID == expectedID {
            console.append("[Cancelled]\n")
            return 130
        }
        console.append("Running…\n")
        let runner = WasmProgramRunner()
        wasmRunner = runner
        return await runner.run(wasm: wasm, projectDirectory: projectURL, console: console, input: pipe)
    }

    // MARK: - Project source collection

    private static let textExtensions: Set<String> = ["c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx", "inc", "inl", "tpp", "ipp"]

    /// The selected file is the entry point. Other sources of the same language in the same folder
    /// that do not define main() are compiled and linked too; every header in the project is available.
    static func gatherSources(projectURL: URL, selected: URL, language: NativeLanguage)
        -> (files: [String: String], sources: [String], problem: String?) {
        let fm = FileManager.default
        let rootPath = projectURL.standardizedFileURL.path
        var files: [String: String] = [:]
        var total = 0
        if let enumerator = fm.enumerator(at: projectURL, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                          options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true, textExtensions.contains(url.pathExtension.lowercased()) else { continue }
                let size = values?.fileSize ?? 0
                guard size <= 2_000_000, total + size <= 16_000_000 else { continue }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { continue }
                files[String(path.dropFirst(rootPath.count + 1))] = text
                total += size
            }
        }
        let selectedPath = selected.standardizedFileURL.path
        guard selectedPath.hasPrefix(rootPath + "/") else {
            return ([:], [], "the file is outside the project folder.")
        }
        let selectedRelative = String(selectedPath.dropFirst(rootPath.count + 1))
        if files[selectedRelative] == nil {
            // Selected file was unreadable or too large; fall back to reading it directly.
            guard let text = try? String(contentsOf: selected, encoding: .utf8) else {
                return ([:], [], "could not read \(selected.lastPathComponent) as UTF-8 text.")
            }
            files[selectedRelative] = text
        }
        var sources = [selectedRelative]
        let directory = (selectedRelative as NSString).deletingLastPathComponent
        for (path, text) in files.sorted(by: { $0.key < $1.key }) where path != selectedRelative {
            let ext = (path as NSString).pathExtension.lowercased()
            guard language.sourceExtensions.contains(ext),
                  (path as NSString).deletingLastPathComponent == directory,
                  text.range(of: #"\bmain\s*\("#, options: .regularExpression) == nil else { continue }
            sources.append(path)
        }
        return (files, sources, nil)
    }
}
