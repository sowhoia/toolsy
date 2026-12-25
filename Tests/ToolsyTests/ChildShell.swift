import Darwin
import Foundation

/// A shell started by a test, which runs a script of the test's own: it can be told to go on (`read line` in the script) and
/// to hand back the pids of what it starts. Killed, with all of those, when the test is over.
final class ChildShell {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    private(set) var children: [pid_t] = []

    init(_ script: String) throws {
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = ["-c", script]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    var pid: pid_t { process.processIdentifier }

    func goOn() {
        input.fileHandleForWriting.write(Data("\n".utf8))
    }

    /// The pid the script prints next (`echo $!`); waits for it.
    func child() throws -> pid_t {
        var text = ""
        while !text.hasSuffix("\n") {
            let byte = output.fileHandleForReading.readData(ofLength: 1)
            if byte.isEmpty { break }
            text += String(decoding: byte, as: UTF8.self)
        }
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { throw CocoaError(.fileReadCorruptFile) }
        children.append(pid)
        return pid
    }

    deinit {
        for child in children { kill(child, SIGKILL) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
