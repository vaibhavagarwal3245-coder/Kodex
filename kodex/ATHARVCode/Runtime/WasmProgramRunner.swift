import Foundation

/// Runs a compiled WASI program with WAMR (interpreter) and streams its output to the console.
final class WasmProgramRunner {
    private(set) var isRunning = false

    /// Returns the process exit code (130 when stopped, 134 on a runtime trap, -1 if it could not start).
    func run(wasm: Data, projectDirectory: URL, console: ConsoleModel, input: InputPipe) async -> Int32 {
        isRunning = true
        defer { isRunning = false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            var outFDs: [Int32] = [0, 0]
            var errFDs: [Int32] = [0, 0]
            guard pipe(&outFDs) == 0 else {
                console.append("Could not create output pipe.\n")
                continuation.resume(returning: -1)
                return
            }
            guard pipe(&errFDs) == 0 else {
                close(outFDs[0]); close(outFDs[1])
                console.append("Could not create error pipe.\n")
                continuation.resume(returning: -1)
                return
            }
            let outRead = outFDs[0], outWrite = outFDs[1]
            let errRead = errFDs[0], errWrite = errFDs[1]
            let stdinFD = input.readFD
            let group = DispatchGroup()

            for descriptor in [outRead, errRead] {
                group.enter()
                let reader = Thread {
                    WasmProgramRunner.drain(descriptor, into: console)
                    close(descriptor)
                    group.leave()
                }
                reader.name = "ATHARV-WASM-output"
                reader.start()
            }

            let runner = Thread {
                var errorBuffer = [CChar](repeating: 0, count: 1024)
                var exitCode: Int32 = -1
                let status: Int32 = wasm.withUnsafeBytes { raw -> Int32 in
                    let base = raw.bindMemory(to: UInt8.self).baseAddress
                    return atharv_wasm_run(base, wasm.count, projectDirectory.path,
                                           stdinFD, outWrite, errWrite, 2 * 1024 * 1024,
                                           &errorBuffer, errorBuffer.count, &exitCode)
                }
                close(outWrite)
                close(errWrite)
                group.wait()                       // all program output is delivered before we report
                let message = String(cString: errorBuffer)
                var result = exitCode
                switch Int(status) {
                case ATHARV_WASM_OK:
                    break
                case ATHARV_WASM_TRAP:
                    console.append("\n\(message)\n")
                    result = 134
                case ATHARV_WASM_STOPPED:
                    console.append("\n[Program stopped]\n")
                    result = 130
                default:
                    console.append("\n\(message)\n")
                    result = -1
                }
                continuation.resume(returning: result)
            }
            runner.name = "ATHARV-WASM-runner"
            runner.stackSize = 16 * 1024 * 1024
            runner.start()
        }
    }

    func stop(input: InputPipe?) {
        atharv_wasm_request_stop()
        input?.closeInput()      // unblocks a program that is waiting for stdin
    }

    private static func drain(_ descriptor: Int32, into console: ConsoleModel) {
        var decoder = UTF8StreamDecoder()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                console.append(decoder.decode(Array(buffer[0..<count])))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        console.append(decoder.flush())
    }
}
