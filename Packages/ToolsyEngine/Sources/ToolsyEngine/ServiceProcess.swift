import Darwin
import Foundation
import Synchronization
import ToolsyShared

/// The one long-lived process of a mod. Unlike `ProcessRunner` it delivers standard output line by line
/// while the program runs, and it has no timeout.
final class ServiceProcess: Sendable {
    enum Event: Sendable {
        case line(Data)
        /// Exit status (128 + signal number when killed) and the end of standard error.
        case exit(status: Int32, errorTail: Data)
    }

    /// A patch longer than this is not a patch but a runaway program; the line is dropped.
    static let maxLineLength = 256 * 1024
    /// Enough for the 2 000 characters a `CommandRun` keeps, even when each takes four bytes.
    static let errorTailLength = 8 * 1024
    /// Lines waiting to be applied. A service that prints faster than its patches are applied loses the oldest
    /// waiting ones; with `maxLineLength` this keeps what waits under 16 MB, where 10 000 waiting lines let a
    /// runaway service hold 2.5 GB of the app's memory.
    static let maxWaitingLines = 64

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let process = Process()
    private let pipes = [Pipe(), Pipe()]
    private let output = Mutex(Output())
    private let streamsClosed = DispatchGroup()

    struct Output: @unchecked Sendable {
        var pendingLine = Data()
        var droppingLine = false
        var reportedDroppedLines = false
        var errorTail = Data()
        var streamIsOpen = [true, true]
        var finished = false
        var streamsTimeoutWork: DispatchWorkItem?
    }

    init(executable: URL, arguments: [String], environment: [String: String], directory: URL, input: Data?) throws {
        // A flood of lines must not grow memory without bound; the exit event is the newest and always kept.
        (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(Self.maxWaitingLines))
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        let inputPipe = input == nil ? nil : Pipe()
        process.standardInput = inputPipe ?? FileHandle.nullDevice

        for index in pipes.indices {
            streamsClosed.enter()
            pipes[index].fileHandleForReading.readabilityHandler = { [self] handle in
                read(from: handle, stream: index)
            }
        }
        // The handlers keep this object alive while the program runs; both are cleared when it ends.
        process.terminationHandler = { [self] process in
            process.terminationHandler = nil
            let status = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
            // Something the service started may keep the pipes open; do not wait forever for that.
            output.withLock { output in
                guard !output.finished else { return }
                let timeoutWork = DispatchWorkItem { [weak self] in
                    self?.finishExit(status: status)
                }
                output.streamsTimeoutWork = timeoutWork
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5, execute: timeoutWork)
            }
            streamsClosed.notify(queue: .global()) { [self] in
                finishExit(status: status)
            }
        }
        do {
            try process.run()
        } catch {
            output.withLock { output in
                output.finished = true
                output.streamsTimeoutWork?.cancel()
                output.streamsTimeoutWork = nil
            }
            closeStreams()
            process.terminationHandler = nil
            continuation.finish()
            throw EngineError("Cannot start \(executable.path(percentEncoded: false)): \(error.localizedDescription)")
        }
        if let input, let inputPipe {
            Self.write(input, to: inputPipe.fileHandleForWriting)
        }
    }

    var processIdentifier: Int32 { process.processIdentifier }

    /// Stops the service and everything it started.
    func terminateGroup(grace: Duration) async {
        await terminateProcessGroup(ledBy: process.processIdentifier, grace: grace)
    }

    private func read(from handle: FileHandle, stream index: Int) {
        let (logDropped, logOversize, shouldClose) = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16 * 1024) { buffer -> (Bool, Bool, Bool) in
            guard let base = buffer.baseAddress else { return (false, false, false) }
            let count = Darwin.read(handle.fileDescriptor, base, buffer.count)
            if count > 0 {
                let chunk = UnsafeBufferPointer(start: base, count: count)
                let (dropped, oversize) = output.withLock { output -> (Bool, Bool) in
                    guard output.streamIsOpen[index] else { return (false, false) }
                    if index == 0 {
                        var anyDropped = false
                        // Yielding under the lock keeps lines in order across handler invocations.
                        let oversize = output.forEachLine(appending: chunk) { line in
                            if case .dropped = continuation.yield(.line(line)) {
                                anyDropped = true
                            }
                        }
                        var dropped = false
                        if anyDropped, !output.reportedDroppedLines {
                            output.reportedDroppedLines = true
                            dropped = true
                        }
                        return (dropped, oversize)
                    } else {
                        output.appendErrorTail(chunk)
                        return (false, false)
                    }
                }
                return (dropped, oversize, false)
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                return (false, false, true)
            }
            return (false, false, false)
        }
        if logDropped {
            logger.notice("a service prints faster than its lines are applied; the oldest waiting lines are dropped")
        }
        if logOversize {
            logger.error("dropped a service output line longer than \(ServiceProcess.maxLineLength) bytes")
        }
        if shouldClose {
            closeStream(index)
        }
    }

    private func finishExit(status: Int32) {
        let shouldFinish = output.withLock { output -> Bool in
            guard !output.finished else { return false }
            output.finished = true
            output.streamsTimeoutWork?.cancel()
            output.streamsTimeoutWork = nil
            return true
        }
        guard shouldFinish else { return }
        closeStreams()
        continuation.yield(.exit(status: status, errorTail: output.withLock(\.errorTail)))
        continuation.finish()
    }

    private func closeStreams() {
        for index in pipes.indices {
            closeStream(index)
        }
    }

    private func closeStream(_ index: Int) {
        let wasOpen = output.withLock { output in
            let wasOpen = output.streamIsOpen[index]
            output.streamIsOpen[index] = false
            // A last line without a trailing newline still counts.
            if wasOpen, index == 0, !output.droppingLine, !output.pendingLine.isEmpty {
                continuation.yield(.line(output.pendingLine))
                output.pendingLine = Data()
            }
            return wasOpen
        }
        guard wasOpen else { return }
        pipes[index].fileHandleForReading.readabilityHandler = nil
        streamsClosed.leave()
    }

    private static func write(_ data: Data, to handle: FileHandle) {
        DispatchQueue.global().async {
            let descriptor = handle.fileDescriptor
            // A service that exits without reading its input must not take the app down with SIGPIPE.
            _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
            data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(descriptor, base + offset, bytes.count - offset)
                    if written > 0 {
                        offset += written
                    } else if errno != EINTR {
                        break
                    }
                }
            }
            do {
                try handle.close()
            } catch {
                logger.error("could not close the input of a service: \(error.localizedDescription)")
            }
        }
    }
}

extension ServiceProcess.Output {
    /// Splits off complete lines using `memchr`. A line that grows past the limit is dropped up to its newline.
    /// Returns true if an oversize line was dropped during this chunk.
    @discardableResult
    mutating func forEachLine(appending chunk: UnsafeBufferPointer<UInt8>, _ emit: (Data) -> Void) -> Bool {
        guard let base = chunk.baseAddress, chunk.count > 0 else { return false }
        var droppedOversize = false
        var offset = 0
        let total = chunk.count
        while offset < total {
            let remaining = total - offset
            let current = base + offset
            if let found = memchr(current, Int32(UInt8(ascii: "\n")), remaining) {
                let segmentCount = UnsafeRawPointer(found) - UnsafeRawPointer(current)
                if !droppingLine {
                    if pendingLine.count + segmentCount <= ServiceProcess.maxLineLength {
                        if pendingLine.isEmpty {
                            emit(Data(bytes: current, count: segmentCount))
                        } else {
                            if segmentCount > 0 {
                                pendingLine.append(current, count: segmentCount)
                            }
                            let line = pendingLine
                            pendingLine = Data()
                            emit(line)
                        }
                    } else {
                        pendingLine = Data()
                        droppedOversize = true
                    }
                } else {
                    pendingLine = Data()
                }
                droppingLine = false
                offset += segmentCount + 1
            } else {
                if !droppingLine {
                    if pendingLine.count + remaining > ServiceProcess.maxLineLength {
                        pendingLine = Data()
                        droppingLine = true
                        droppedOversize = true
                    } else {
                        pendingLine.append(current, count: remaining)
                    }
                }
                break
            }
        }
        return droppedOversize
    }

    /// Appends standard error bytes while keeping the buffer strictly within `errorTailLength`.
    mutating func appendErrorTail(_ chunk: UnsafeBufferPointer<UInt8>) {
        guard let base = chunk.baseAddress, chunk.count > 0 else { return }
        let limit = ServiceProcess.errorTailLength
        if chunk.count >= limit {
            errorTail = Data(bytes: base + (chunk.count - limit), count: limit)
        } else {
            let combined = errorTail.count + chunk.count
            if combined > limit {
                let keep = limit - chunk.count
                var next = Data(capacity: limit)
                if keep > 0 {
                    next.append(errorTail.suffix(keep))
                }
                next.append(base, count: chunk.count)
                errorTail = next
            } else {
                errorTail.append(base, count: chunk.count)
            }
        }
    }
}
