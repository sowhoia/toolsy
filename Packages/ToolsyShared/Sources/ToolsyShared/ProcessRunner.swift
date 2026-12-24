import Darwin
import Foundation
import Synchronization

public struct ProcessRunnerError: LocalizedError, Equatable, Sendable {
    public let message: String

    public var errorDescription: String? { message }
}

/// Runs a program to completion with bounded time and bounded output.
public enum ProcessRunner {
    public struct Request: Sendable {
        public var executable: URL
        public var arguments: [String]
        /// The complete environment; nothing is inherited from the calling process.
        public var environment: [String: String]
        public var currentDirectory: URL?
        /// Written to the program's stdin, which is then closed. Without it stdin is `/dev/null`.
        public var stdin: Data?
        /// Seconds after which the program and everything it started are killed.
        public var timeout: TimeInterval
        /// Bytes kept per output stream; anything beyond is read and dropped.
        public var outputLimit: Int

        public init(
            executable: URL,
            arguments: [String] = [],
            environment: [String: String] = [:],
            currentDirectory: URL? = nil,
            stdin: Data? = nil,
            timeout: TimeInterval = ModCommand.defaultTimeout,
            outputLimit: Int = 1024 * 1024
        ) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.currentDirectory = currentDirectory
            self.stdin = stdin
            self.timeout = timeout
            self.outputLimit = outputLimit
        }
    }

    /// Non-zero exits and timeouts are reported in the result. The call throws only when the program
    /// cannot be started or the surrounding task is cancelled (which also kills the program).
    public static func run(_ request: Request) async throws -> CommandResult {
        let execution = Execution(request: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { execution.start(resuming: $0) }
        } onCancel: {
            execution.cancel()
        }
    }
}

private final class Execution: Sendable {
    private struct State: @unchecked Sendable {
        var output = [Data(), Data()]
        var streamIsOpen = [true, true]
        var launched = false
        var pid: pid_t = 0
        var finished = false
        var timedOut = false
        var cancelled = false
        var resumed = false
        var stdinClosed = false
        var stdinWriteSource: (any DispatchSourceWrite)?
        var timeoutWork: DispatchWorkItem?
        var killWork: DispatchWorkItem?
        var streamsTimeoutWork: DispatchWorkItem?
        var terminateDeadline: ContinuousClock.Instant?
    }

    private let request: ProcessRunner.Request
    private let process = Process()
    private let outputPipes = [Pipe(), Pipe()]
    private let inputPipe: Pipe?
    private let streamsClosed = DispatchGroup()
    private let state = Mutex(State())

    init(request: ProcessRunner.Request) {
        self.request = request
        inputPipe = request.stdin == nil ? nil : Pipe()
    }

    deinit {
        closeInput()
    }

    func start(resuming continuation: CheckedContinuation<CommandResult, any Error>) {
        process.executableURL = request.executable
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = request.currentDirectory
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = outputPipes[0]
        process.standardError = outputPipes[1]

        for index in outputPipes.indices {
            streamsClosed.enter()
            outputPipes[index].fileHandleForReading.readabilityHandler = { [self] handle in
                read(from: handle, stream: index)
            }
        }
        process.terminationHandler = { [self] process in
            let deadline = state.withLock { state -> ContinuousClock.Instant? in
                state.finished = true
                state.timeoutWork?.cancel()
                state.timeoutWork = nil
                state.killWork?.cancel()
                state.killWork = nil
                return state.terminateDeadline
            }
            let pid = process.processIdentifier
            let reason = process.terminationReason
            let status = process.terminationStatus
            process.terminationHandler = nil

            if pid > 1 && Self.hasMembers(ofGroup: pid) {
                Self.stopLeftoversAsync(ofGroup: pid, deadline: deadline) { [self] in
                    awaitStreamsAndResume(terminationReason: reason, terminationStatus: status, continuation: continuation)
                }
            } else {
                awaitStreamsAndResume(terminationReason: reason, terminationStatus: status, continuation: continuation)
            }
        }

        let alreadyCancelled = state.withLock { state -> Bool in
            guard state.cancelled else { return false }
            state.finished = true
            state.resumed = true
            return true
        }
        if alreadyCancelled {
            closeStreams()
            process.terminationHandler = nil
            closeInput()
            try? inputPipe?.fileHandleForReading.close()
            continuation.resume(throwing: CancellationError())
            return
        }

        do {
            try process.run()
        } catch {
            state.withLock { state in
                state.finished = true
                state.resumed = true
                state.timeoutWork?.cancel()
                state.timeoutWork = nil
                state.killWork?.cancel()
                state.killWork = nil
            }
            closeStreams()
            process.terminationHandler = nil
            closeInput()
            try? inputPipe?.fileHandleForReading.close()
            continuation.resume(throwing: ProcessRunnerError(
                message: "Cannot start \(request.executable.path(percentEncoded: false)): \(error.localizedDescription)"
            ))
            return
        }

        let cancelledBeforeLaunch = state.withLock { state -> Bool in
            state.launched = true
            state.pid = process.processIdentifier
            if !state.finished {
                let work = DispatchWorkItem { [weak self] in
                    self?.expire()
                }
                state.timeoutWork = work
                DispatchQueue.global().asyncAfter(deadline: .now() + request.timeout, execute: work)
            }
            return state.cancelled
        }
        if cancelledBeforeLaunch {
            closeInput()
            terminate()
        } else if let data = request.stdin {
            writeInput(data)
        }
    }

    func cancel() {
        state.withLock { $0.cancelled = true }
        closeInput()
        terminate()
    }

    private func expire() {
        let expired = state.withLock { state -> Bool in
            guard !state.finished else { return false }
            state.timedOut = true
            return true
        }
        if expired {
            terminate()
        }
    }

    private func terminate() {
        let pid = state.withLock { state -> pid_t? in
            guard state.launched, !state.finished else { return nil }
            if state.terminateDeadline == nil {
                state.terminateDeadline = ContinuousClock.now + .seconds(2)
                let work = DispatchWorkItem { [weak self] in
                    self?.signalProcessGroup(SIGKILL)
                }
                state.killWork = work
                DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: work)
            }
            return state.pid
        }
        if let pid, pid > 1 {
            kill(-pid, SIGTERM)
        }
    }

    private static func hasMembers(ofGroup group: pid_t) -> Bool {
        kill(-group, 0) == 0 || errno == EPERM
    }

    /// A program's run ends when it exits, and whatever it left running in its process group goes with it:
    /// otherwise the timeout, which only watches the program, would never reach those processes, and a
    /// root helper's lock would be released while they still worked on the files it guards. TERM first,
    /// then KILL for what ignores it, polled asynchronously with exponential backoff. Only a mod's service
    /// is meant to run on, and it is not run here.
    private static func stopLeftoversAsync(
        ofGroup group: pid_t,
        deadline existingDeadline: ContinuousClock.Instant?,
        completion: @escaping @Sendable () -> Void
    ) {
        let backoff: [TimeInterval] = [0.002, 0.005, 0.010, 0.020, 0.050]
        let finalDeadline = existingDeadline ?? (ContinuousClock.now + .seconds(2))

        @Sendable func waitAfterKill(deadline killDeadline: ContinuousClock.Instant) {
            guard hasMembers(ofGroup: group), ContinuousClock.now < killDeadline else {
                completion()
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.005) {
                waitAfterKill(deadline: killDeadline)
            }
        }

        @Sendable func poll(step: Int) {
            guard hasMembers(ofGroup: group) else {
                completion()
                return
            }
            let now = ContinuousClock.now
            if now >= finalDeadline {
                kill(-group, SIGKILL)
                waitAfterKill(deadline: ContinuousClock.now + .milliseconds(200))
                return
            }
            let remaining = finalDeadline - now
            let remainingSeconds = TimeInterval(remaining.components.seconds)
                + TimeInterval(remaining.components.attoseconds) / 1e18
            let delay = min(backoff[step], max(0.001, remainingSeconds))
            let nextStep = min(step + 1, backoff.count - 1)
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                poll(step: nextStep)
            }
        }

        // Run off Foundation's process reaper queue.
        DispatchQueue.global().async {
            guard hasMembers(ofGroup: group) else {
                completion()
                return
            }
            kill(-group, SIGTERM)
            poll(step: 0)
        }
    }

    private func awaitStreamsAndResume(
        terminationReason: Process.TerminationReason,
        terminationStatus: Int32,
        continuation: CheckedContinuation<CommandResult, any Error>
    ) {
        // Something the program started outside its group may keep the pipes open; do not wait forever for that.
        state.withLock { state in
            guard !state.resumed else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.finishAndResume(
                    terminationReason: terminationReason,
                    terminationStatus: terminationStatus,
                    continuation: continuation
                )
            }
            state.streamsTimeoutWork = item
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5, execute: item)
        }
        streamsClosed.notify(queue: .global()) { [self] in
            finishAndResume(
                terminationReason: terminationReason,
                terminationStatus: terminationStatus,
                continuation: continuation
            )
        }
    }

    private func finishAndResume(
        terminationReason: Process.TerminationReason,
        terminationStatus: Int32,
        continuation: CheckedContinuation<CommandResult, any Error>
    ) {
        let shouldFinish = state.withLock { state -> Bool in
            guard !state.resumed else { return false }
            state.resumed = true
            state.streamsTimeoutWork?.cancel()
            state.streamsTimeoutWork = nil
            return true
        }
        guard shouldFinish else { return }
        closeInput()
        closeStreams()
        let (result, wasCancelled) = state.withLock { state in
            let signalled = terminationReason == .uncaughtSignal
            let result = CommandResult(
                exitCode: signalled ? 128 + terminationStatus : terminationStatus,
                stdout: state.output[0],
                stderr: state.output[1],
                timedOut: state.timedOut
            )
            state.output = [Data(), Data()]
            return (result, state.cancelled)
        }
        if wasCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            continuation.resume(returning: result)
        }
    }

    /// Foundation starts every child as the leader of its own process group, so signalling the
    /// group also reaches whatever the program spawned.
    private func signalProcessGroup(_ signal: Int32) {
        let pid = state.withLock { state -> pid_t? in
            guard state.launched, !state.finished else { return nil }
            return state.pid
        }
        if let pid, pid > 1 {
            kill(-pid, signal)
        }
    }

    private func read(from handle: FileHandle, stream index: Int) {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16 * 1024) { buffer in
            guard let base = buffer.baseAddress else { return }
            let count = Darwin.read(handle.fileDescriptor, base, buffer.count)
            if count > 0 {
                state.withLock { state in
                    let room = request.outputLimit - state.output[index].count
                    if room > 0 {
                        let toCopy = min(count, room)
                        state.output[index].append(base, count: toCopy)
                    }
                }
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                closeStream(index)
            }
        }
    }

    private func closeStreams() {
        for index in outputPipes.indices {
            closeStream(index)
        }
    }

    private func closeStream(_ index: Int) {
        let wasOpen = state.withLock { state -> Bool in
            let wasOpen = state.streamIsOpen[index]
            state.streamIsOpen[index] = false
            return wasOpen
        }
        guard wasOpen else { return }
        outputPipes[index].fileHandleForReading.readabilityHandler = nil
        streamsClosed.leave()
    }

    private func closeInput() {
        let (source, shouldCloseHandle) = state.withLock { state -> ((any DispatchSourceWrite)?, Bool) in
            if let source = state.stdinWriteSource.take() {
                state.stdinClosed = true
                return (source, false)
            }
            guard !state.stdinClosed else { return (nil, false) }
            state.stdinClosed = true
            return (nil, true)
        }
        if let source {
            source.cancel()
        } else if shouldCloseHandle {
            try? inputPipe?.fileHandleForWriting.close()
        }
    }

    private func writeInput(_ data: Data) {
        guard let handle = inputPipe?.fileHandleForWriting else { return }
        let shouldCloseHandle = state.withLock { state -> Bool in
            guard !state.stdinClosed, !state.finished, !state.cancelled else {
                let shouldClose = !state.stdinClosed
                state.stdinClosed = true
                return shouldClose
            }
            if data.isEmpty {
                state.stdinClosed = true
                return true
            }
            let descriptor = handle.fileDescriptor
            guard descriptor >= 0 else {
                state.stdinClosed = true
                return true
            }
            // A program that exits without reading its input must not take us down with SIGPIPE.
            _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                state.stdinClosed = true
                return true
            }

            let writeQueue = DispatchQueue(label: "app.toolsy.process-runner.stdin")
            let source = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: writeQueue)
            let offset = Mutex(0)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let done = data.withUnsafeBytes { bytes -> Bool in
                    guard let base = bytes.baseAddress else { return true }
                    var currentOffset = offset.withLock { $0 }
                    while currentOffset < bytes.count {
                        let written = Darwin.write(descriptor, base + currentOffset, bytes.count - currentOffset)
                        if written > 0 {
                            currentOffset += written
                        } else if errno == EINTR {
                            continue
                        } else if errno == EAGAIN || errno == EWOULDBLOCK {
                            offset.withLock { $0 = currentOffset }
                            return false
                        } else {
                            return true
                        }
                    }
                    offset.withLock { $0 = currentOffset }
                    return true
                }
                if done {
                    self.closeInput()
                }
            }
            source.setCancelHandler {
                try? handle.close()
            }
            state.stdinWriteSource = source
            // Resume while holding the lock so any later cancel() always operates on a resumed source.
            source.resume()
            return false
        }
        if shouldCloseHandle {
            try? handle.close()
        }
    }
}
