import CryptoKit
import Darwin
import Foundation
import os
import Synchronization
import ToolsyHelperXPC
import ToolsyShared

/// Talks to the privileged helper over XPC and installs it. This is what the app hands the engine.
public struct HelperClient: PrivilegedExecuting, SystemMaintaining {
    struct Configuration: Sendable {
        var installedHelper: URL
        var launchdPlist: URL
        var bundledHelper: URL
        /// A new, not yet resumed connection to the helper.
        var connect: @Sendable () -> NSXPCConnection
        var installLayout: InstallLayout
        /// Runs a shell command as root, showing the administrator prompt.
        var runAsAdministrator: @Sendable (String) async throws -> Void
        var timeouts: Timeouts

        static var production: Configuration {
            Configuration(
                installedHelper: HelperConstants.installedHelper,
                launchdPlist: HelperConstants.launchdPlist,
                bundledHelper: Bundle.main.bundleURL.appending(path: "Contents/\(HelperConstants.bundledHelperPath)"),
                // The privileged bootstrap holds only system daemons: no user process can register this name there.
                connect: { NSXPCConnection(machServiceName: HelperConstants.label, options: .privileged) },
                installLayout: .production,
                runAsAdministrator: AdministratorPrompt.run(shellCommand:),
                timeouts: Timeouts()
            )
        }
    }

    /// Upper bounds on every wait, so a helper that stops answering cannot hang the app.
    struct Timeouts: Sendable {
        /// Includes launchd starting the helper on demand, which can take seconds on a busy Mac; a
        /// premature give-up would make `status()` ask for a needless reinstall.
        var hello: Duration = .seconds(10)
        var operation: Duration = .seconds(30)
        /// Writing up to 64 MB into the store.
        var approve: Duration = .seconds(120)
        /// The longest command timeout, plus the helper's grace period for killing it.
        var run: Duration = .seconds(ModCommand.maxTimeout + 30)
        /// The helper's own timeouts for every step of the reclaim, plus the grace period for each kill.
        var reclaimMemory: Duration = .seconds(180)
        /// From the end of the install script until the new helper answers.
        var startAfterInstall: Duration = .seconds(15)
    }

    let configuration: Configuration
    private static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "helper-client")

    /// The client for the helper bundled in the running app.
    public init() {
        self.init(configuration: .production)
    }

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    // MARK: PrivilegedExecuting

    public func status() async -> HelperStatus {
        let launchdPlist = configuration.launchdPlist
        let installedHelper = configuration.installedHelper
        let bundledHelper = configuration.bundledHelper
        let fileStatus = await Task.detached(priority: .utility) { () -> HelperStatus? in
            let files = FileManager.default
            guard files.fileExists(atPath: launchdPlist.path(percentEncoded: false)),
                  files.fileExists(atPath: installedHelper.path(percentEncoded: false)) else {
                return .notInstalled
            }
            do {
                guard try Self.filesEqual(installedHelper, bundledHelper) else {
                    return .needsUpdate
                }
                return nil
            } catch {
                // Installing again either fixes this or fails with the underlying reason.
                Self.logger.error("cannot compare the installed helper with the bundled one: \(error.localizedDescription, privacy: .public)")
                return .needsUpdate
            }
        }.value
        if let fileStatus { return fileStatus }
        // A helper that rejects this build of the app, speaks another protocol or does not answer at
        // all is repaired the same way: by installing again.
        return (try? await hello()) == HelperConstants.protocolVersion ? .ready : .needsUpdate
    }

    static func filesEqual(_ installed: URL, _ bundled: URL) throws -> Bool {
        let fdA = open(installed.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fdA >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fdA) }
        let fdB = open(bundled.path(percentEncoded: false), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fdB >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fdB) }

        var statA = stat()
        guard fstat(fdA, &statA) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var statB = stat()
        guard fstat(fdB, &statB) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

        guard statA.st_mode & S_IFMT == S_IFREG, statB.st_mode & S_IFMT == S_IFREG else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EISDIR))
        }
        for descriptor in [fdA, fdB] {
            let flags = fcntl(descriptor, F_GETFL)
            if flags >= 0, (flags & O_NONBLOCK) != 0 {
                _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK)
            }
        }
        if statA.st_dev == statB.st_dev && statA.st_ino == statB.st_ino {
            return true
        }
        if statA.st_size != statB.st_size {
            return false
        }

        let chunkSize = 64 * 1024
        return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkSize * 2) { buffer in
            guard let baseA = buffer.baseAddress else { return false }
            let baseB = baseA + chunkSize

            func readChunk(_ fd: Int32, into dest: UnsafeMutablePointer<UInt8>) throws -> Int {
                var total = 0
                while total < chunkSize {
                    let count = Darwin.read(fd, dest + total, chunkSize - total)
                    if count > 0 {
                        total += count
                    } else if count == 0 {
                        break
                    } else if errno != EINTR {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                }
                return total
            }

            while true {
                let countA = try readChunk(fdA, into: baseA)
                let countB = try readChunk(fdB, into: baseB)
                if countA != countB { return false }
                if countA == 0 { return true }
                if memcmp(baseA, baseB, countA) != 0 { return false }
            }
        }
    }

    static func sha256(of url: URL) throws -> String {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw PrivilegedError.rejected("Cannot read the bundled helper \(path): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw PrivilegedError.rejected("Cannot inspect the bundled helper \(path): \(String(cString: strerror(errno)))")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw PrivilegedError.rejected("The bundled helper is not a regular file: \(path)")
        }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        var hasher = SHA256()
        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64 * 1024) { buffer in
            guard let base = buffer.baseAddress else { return }
            while true {
                let count = Darwin.read(fd, base, buffer.count)
                if count > 0 {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                } else if count == 0 {
                    break
                } else if errno != EINTR {
                    throw PrivilegedError.rejected("Cannot read the bundled helper \(path): \(String(cString: strerror(errno)))")
                }
            }
        }
        return Hex.encode(hasher.finalize())
    }

    public func install() async throws {
        let bundledHelper = configuration.bundledHelper
        let helperSHA256 = try await Task.detached(priority: .utility) {
            try Self.sha256(of: bundledHelper)
        }.value
        let command = try InstallScript.installCommand(
            layout: configuration.installLayout,
            bundledHelper: bundledHelper,
            helperSHA256: helperSHA256,
            cdhash: CodeIdentity.currentCDHash(),
            clientUID: getuid()
        )
        try await configuration.runAsAdministrator(command)
        let deadline = ContinuousClock.now + configuration.timeouts.startAfterInstall
        var lastError: (any Error)?
        while ContinuousClock.now < deadline {
            do {
                let version = try await hello()
                guard version == HelperConstants.protocolVersion else {
                    throw PrivilegedError.rejected("The installed helper speaks protocol \(version), expected \(HelperConstants.protocolVersion).")
                }
                return
            } catch let error as PrivilegedError where error.isConnectionFailure {
                lastError = error
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw PrivilegedError.connection("the helper did not start after installation (\(lastError?.localizedDescription ?? "no answer"))")
    }

    public func uninstall() async throws {
        do {
            try await call(timeout: configuration.timeouts.operation) { helper, finish in
                helper.uninstall { finish(Self.completion($0)) }
            }
        } catch let error as PrivilegedError where error.isConnectionFailure {
            let files = FileManager.default
            let leftovers = [configuration.launchdPlist, configuration.installedHelper, URL(filePath: configuration.installLayout.store)]
            guard leftovers.contains(where: { files.fileExists(atPath: $0.path(percentEncoded: false)) }) else { return }
            Self.logger.notice("the helper cannot remove itself (\(error.localizedDescription, privacy: .public)); asking for an administrator")
            try await configuration.runAsAdministrator(InstallScript.removalCommand(layout: configuration.installLayout))
        }
    }

    public func approvedMods() async throws -> [String: String] {
        try await perform(timeout: configuration.timeouts.operation) { helper, finish in
            helper.approvedMods { digests, error in
                let result = Self.completion(error).flatMap { () -> Result<[String: String], PrivilegedError> in
                    guard let digests else {
                        return .failure(.rejected("the helper returned a malformed list of approved mods"))
                    }
                    var converted: [String: String] = [:]
                    converted.reserveCapacity(digests.count)
                    for (rawKey, rawValue) in digests {
                        guard let key = rawKey as? String, let value = rawValue as? String else {
                            return .failure(.rejected("the helper returned a malformed list of approved mods"))
                        }
                        converted[key] = value
                    }
                    return .success(converted)
                }
                finish(result)
            }
        }
    }

    public func approve(modID: String, payload: ModPayload) async throws {
        try await perform(timeout: configuration.timeouts.approve) { helper, finish in
            helper.approve(modID: modID, files: payload.files as NSDictionary, executables: payload.executables.sorted() as NSArray) {
                finish(Self.completion($0, modID: modID))
            }
        }
    }

    public func revoke(modID: String, keepingData: Bool) async throws {
        try await perform(timeout: configuration.timeouts.operation) { helper, finish in
            helper.revoke(modID: modID, keepingData: keepingData) { finish(Self.completion($0, modID: modID)) }
        }
    }

    public func run(modID: String, command: String, input: CommandInput) async throws -> CommandResult {
        let data: Data
        do {
            data = try JSONEncoder().encode(input)
        } catch {
            throw PrivilegedError.rejected("The command input cannot be encoded: \(error.localizedDescription)")
        }
        return try await perform(timeout: configuration.timeouts.run) { helper, finish in
            helper.run(modID: modID, command: command, input: data) { exitCode, stdout, stderr, timedOut, error in
                finish(Self.completion(error, modID: modID).map {
                    CommandResult(exitCode: exitCode, stdout: stdout, stderr: stderr, timedOut: timedOut)
                })
            }
        }
    }

    // MARK: SystemMaintaining

    public func reclaimMemory() async throws -> MemoryReclaimReport {
        try await perform(timeout: configuration.timeouts.reclaimMemory) { helper, finish in
            helper.reclaimMemory { flushed, warned, error in
                finish(Self.completion(error).map { MemoryReclaimReport(diskCacheFlushed: flushed, pressureWarningSent: warned) })
            }
        }
    }

    // MARK: Calls

    private func hello() async throws -> Int {
        try await call(timeout: configuration.timeouts.hello) { helper, finish in
            helper.hello { finish(.success($0)) }
        }
    }

    /// A call whose connection failure is reported as `.helperUnavailable` when the helper turns out to
    /// be missing or outdated, which is what the app can act on.
    private func perform<Value: Sendable>(
        timeout: Duration,
        _ send: (any HelperXPCProtocol, @escaping @Sendable (Result<Value, PrivilegedError>) -> Void) -> Void
    ) async throws -> Value {
        do {
            return try await call(timeout: timeout, send)
        } catch let error as PrivilegedError where error.isConnectionFailure {
            let status = await status()
            throw status == .ready ? error : PrivilegedError.helperUnavailable(status)
        }
    }

    /// Sends one message on a fresh connection and waits for exactly one outcome: the reply, a
    /// connection error, the timeout or cancellation of the calling task, whichever comes first.
    /// Giving up only stops waiting: the helper finishes what it started and drops the reply.
    private func call<Value: Sendable>(
        timeout: Duration,
        _ send: (any HelperXPCProtocol, @escaping @Sendable (Result<Value, PrivilegedError>) -> Void) -> Void
    ) async throws -> Value {
        let connection = configuration.connect()
        connection.remoteObjectInterface = HelperInterface.shared
        let pending = PendingCall<Value>(connection: connection)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pending.start(continuation) else { return }
                connection.resume()
                let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                    pending.finish(.failure(PrivilegedError.connection(error.localizedDescription)))
                }
                guard let helper = proxy as? any HelperXPCProtocol else {
                    pending.finish(.failure(PrivilegedError.connection("the connection has no helper interface")))
                    return
                }
                pending.scheduleTimeout(timeout)
                send(helper) { pending.finish($0.mapError { $0 }) }
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()))
        }
    }

    private static func completion(_ error: NSError?, modID: String = "") -> Result<Void, PrivilegedError> {
        guard let error else { return .success(()) }
        guard error.domain == HelperFailure.domain else {
            return .failure(.connection(error.localizedDescription))
        }
        switch HelperFailure(rawValue: error.code) {
        case .notApproved: return .failure(.notApproved(modID: modID))
        case .busy: return .failure(.busy)
        case .rejected, nil: return .failure(.rejected(error.localizedDescription))
        }
    }
}

/// The state of one call, shared by the reply, the error handler, the timer and cancellation.
/// The first outcome resumes the continuation, cancels the timeout and invalidates the connection;
/// later ones do nothing.
private final class PendingCall<Value: Sendable>: Sendable {
    // NSXPCConnection and DispatchWorkItem are not marked Sendable, but all access is serialized by
    // `state`, and only thread-safe `invalidate()` / `cancel()` are called on them after taking them out.
    private struct State: @unchecked Sendable {
        var continuation: CheckedContinuation<Value, any Error>?
        var connection: NSXPCConnection?
        var timeoutWorkItem: DispatchWorkItem?
        var finished = false
    }

    private struct Cleanup: @unchecked Sendable {
        let continuation: CheckedContinuation<Value, any Error>?
        let connection: NSXPCConnection?
        let timeoutWorkItem: DispatchWorkItem?
    }

    private let state: Mutex<State>

    init(connection: NSXPCConnection) {
        self.state = Mutex(State(connection: connection))
    }

    /// Returns false when the call was already cancelled, in which case the continuation has been resumed.
    func start(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
        let cleanup = state.withLock { state -> Cleanup? in
            if !state.finished {
                state.continuation = continuation
                return nil
            }
            return Cleanup(
                continuation: continuation,
                connection: state.connection.take(),
                timeoutWorkItem: state.timeoutWorkItem.take()
            )
        }
        guard let cleanup else { return true }
        cleanup.timeoutWorkItem?.cancel()
        cleanup.connection?.invalidate()
        cleanup.continuation?.resume(throwing: CancellationError())
        return false
    }

    func scheduleTimeout(_ timeout: Duration) {
        state.withLock { state in
            guard !state.finished else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.finish(.failure(PrivilegedError.connection("the helper did not answer within \(timeout)")))
            }
            state.timeoutWorkItem = item
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval, execute: item)
        }
    }

    func finish(_ result: Result<Value, any Error>) {
        let cleanup = state.withLock { state -> Cleanup? in
            guard !state.finished else { return nil }
            state.finished = true
            // `continuation` is nil when cancelled before `start`, which then resumes it.
            return Cleanup(
                continuation: state.continuation.take(),
                connection: state.connection.take(),
                timeoutWorkItem: state.timeoutWorkItem.take()
            )
        }
        guard let cleanup else { return }
        cleanup.timeoutWorkItem?.cancel()
        cleanup.connection?.invalidate()
        cleanup.continuation?.resume(with: result)
    }
}

extension PrivilegedError {
    /// The helper could not be reached or did not answer, as opposed to answering with a refusal.
    var isConnectionFailure: Bool {
        if case .connection = self { true } else { false }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
