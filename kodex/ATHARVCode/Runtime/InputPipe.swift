import Foundation

/// A pipe that carries console input to a running program (Python or WebAssembly).
/// Writes happen on a private serial queue so a full pipe can never block the UI.
final class InputPipe {
    private(set) var readFD: Int32 = -1
    private var writeFD: Int32 = -1
    private let queue = DispatchQueue(label: "com.atharv.atharvcode.stdin")

    init?() {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        readFD = fds[0]
        writeFD = fds[1]
    }

    func send(_ string: String) {
        let bytes = Array(string.utf8)
        queue.async { [weak self] in
            guard let self = self, self.writeFD >= 0 else { return }
            var offset = 0
            while offset < bytes.count {
                let written = bytes.withUnsafeBytes { raw -> Int in
                    write(self.writeFD, raw.baseAddress! + offset, bytes.count - offset)
                }
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    /// Signals end-of-file to the program (like Ctrl-D).
    func closeInput() {
        queue.async { [weak self] in
            guard let self = self, self.writeFD >= 0 else { return }
            close(self.writeFD)
            self.writeFD = -1
        }
    }

    /// Releases both ends. Call after the program has finished.
    func closeAll() {
        queue.sync {
            if writeFD >= 0 { close(writeFD); writeFD = -1 }
            if readFD >= 0 { close(readFD); readFD = -1 }
        }
    }
}
