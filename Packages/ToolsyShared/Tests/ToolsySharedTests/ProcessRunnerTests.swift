import Foundation
import Testing
@testable import ToolsyShared

private func shell(_ script: String, stdin: Data? = nil, timeout: TimeInterval = 10, outputLimit: Int = 1024 * 1024) -> ProcessRunner.Request {
    ProcessRunner.Request(
        executable: URL(filePath: "/bin/sh"), arguments: ["-c", script],
        environment: ["PATH": "/usr/bin:/bin"], stdin: stdin, timeout: timeout, outputLimit: outputLimit
    )
}

private func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
}

private func isAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

@Suite struct ProcessRunnerTests {
    @Test func capturesOutputAndExitCode() async throws {
        let result = try await ProcessRunner.run(shell("echo out; echo err >&2; exit 3"))
        #expect(result.exitCode == 3)
        #expect(text(result.stdout) == "out\n")
        #expect(text(result.stderr) == "err\n")
        #expect(!result.timedOut && !result.succeeded)
    }

    @Test func passesArgumentsEnvironmentAndDirectory() async throws {
        let directory = try TemporaryDirectory()
        try directory.write("from the working directory", to: "marker.txt")
        var request = shell(#"echo "$GREETING $0 $1"; cat marker.txt"#)
        request.arguments += ["zero", "one"]
        request.environment["GREETING"] = "hello"
        request.currentDirectory = directory.url
        let result = try await ProcessRunner.run(request)
        #expect(text(result.stdout) == "hello zero one\nfrom the working directory")
        #expect(result.succeeded)
    }

    @Test func doesNotInheritTheCallersEnvironment() async throws {
        let result = try await ProcessRunner.run(shell(#"echo "home=[$HOME]""#))
        #expect(text(result.stdout) == "home=[]\n")
    }

    @Test func feedsStandardInput() async throws {
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        var request = ProcessRunner.Request(executable: URL(filePath: "/bin/cat"), stdin: payload)
        request.timeout = 10
        let result = try await ProcessRunner.run(request)
        #expect(result.stdout == payload)
    }

    @Test func survivesAProgramThatIgnoresItsInput() async throws {
        // Far more than a pipe buffer holds: the write would raise SIGPIPE if it were not suppressed.
        let result = try await ProcessRunner.run(shell("exit 0", stdin: Data(count: 4 * 1024 * 1024)))
        #expect(result.succeeded)
    }

    @Test func standardInputIsEmptyByDefault() async throws {
        let result = try await ProcessRunner.run(shell("wc -c | tr -d ' '"))
        #expect(text(result.stdout) == "0\n")
    }

    @Test func killsTheWholeProcessGroupOnTimeout() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(shell("sleep 30 & echo $!; wait", timeout: 0.3))
        #expect(result.timedOut && !result.succeeded)
        #expect(result.exitCode == 128 + SIGTERM)
        #expect(Date().timeIntervalSince(started) < 5)
        let grandchild = try #require(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntilGone(grandchild)
    }

    @Test func escalatesToKillWhenTermIsIgnored() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(shell("trap '' TERM; sleep 30", timeout: 0.2))
        #expect(result.timedOut)
        #expect(Date().timeIntervalSince(started) < 6)
    }

    @Test func stopsWhatTheProgramLeftRunningInsteadOfWaiting() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(shell("sleep 30 & echo $!"))
        #expect(result.succeeded)
        #expect(Date().timeIntervalSince(started) < 3)
        let leftover = try #require(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntilGone(leftover)
    }

    /// Once its program had exited, nothing watched the group any more: neither the timeout nor KILL reached a
    /// descendant that ignores TERM, so it ran on, past the app quitting, and as root in the helper.
    @Test func killsALeftoverThatIgnoresTerm() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(shell("(trap '' TERM; exec sleep 30) & echo $!"))
        #expect(result.succeeded)
        #expect(Date().timeIntervalSince(started) < 5)
        let leftover = try #require(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntilGone(leftover)
    }

    @Test func aTimeoutReachesDescendantsAfterTheProgramDied() async throws {
        let started = Date()
        let result = try await ProcessRunner.run(shell("(trap '' TERM; exec sleep 30) & echo $!; wait", timeout: 0.3))
        #expect(result.timedOut)
        #expect(Date().timeIntervalSince(started) < 6)
        let leftover = try #require(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntilGone(leftover)
    }

    /// A killed orphan lingers until launchd reaps it, a moment later.
    private func waitUntilGone(_ pid: Int32, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<50 where isAlive(pid) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!isAlive(pid), "process \(pid) is still running", sourceLocation: sourceLocation)
    }

    @Test func boundsCapturedOutput() async throws {
        let result = try await ProcessRunner.run(shell("head -c 300000 /dev/zero; echo tail >&2", outputLimit: 1000))
        #expect(result.stdout.count == 1000)
        #expect(text(result.stderr) == "tail\n")
        #expect(result.succeeded)
    }

    @Test func reportsSignals() async throws {
        let result = try await ProcessRunner.run(shell("kill -KILL $$"))
        #expect(result.exitCode == 128 + SIGKILL)
        #expect(!result.timedOut)
    }

    @Test func throwsWhenTheProgramCannotStart() async {
        await #expect(throws: ProcessRunnerError.self) {
            try await ProcessRunner.run(ProcessRunner.Request(executable: URL(filePath: "/nonexistent/tool")))
        }
    }

    @Test func cancellationKillsTheProgram() async throws {
        let directory = try TemporaryDirectory()
        let pidFile = directory.url.appending(path: "pid")
        let task = Task {
            try await ProcessRunner.run(shell("echo $$ > '\(pidFile.path(percentEncoded: false))'; sleep 30"))
        }
        var pid: Int32?
        for _ in 0..<100 where pid == nil {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let child = try #require(pid)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await waitUntilGone(child)
    }

    @Test func alreadyCancelledTaskDoesNotLaunchProgram() async throws {
        let directory = try TemporaryDirectory()
        let marker = directory.url.appending(path: "ran")
        let gate = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            for await _ in gate.stream {}
            #expect(Task.isCancelled)
            return try await ProcessRunner.run(shell("touch '\(marker.path(percentEncoded: false))'", stdin: Data("hello".utf8)))
        }
        task.cancel()
        gate.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
    }

    @Test func detachedDescendantHoldingPipesOpenDoesNotHang() async throws {
        let started = ContinuousClock.now
        let script = #"""
            /usr/bin/perl -MPOSIX -e '
                my $pid = fork();
                if ($pid == 0) {
                    POSIX::setsid();
                    sleep 30;
                    exit 0;
                }
                print "$pid\n";
            '
            """#
        let result = try await ProcessRunner.run(shell(script, timeout: 10))
        let detachedPID = try #require(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { _ = kill(detachedPID, SIGKILL) }
        #expect(result.succeeded)
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func handlesZeroAndExactOutputLimits() async throws {
        let zero = try await ProcessRunner.run(shell("printf 'abcdef'; printf 'ghijkl' >&2", outputLimit: 0))
        #expect(zero.succeeded)
        #expect(zero.stdout.isEmpty)
        #expect(zero.stderr.isEmpty)

        let exact = try await ProcessRunner.run(shell("printf '12345'", outputLimit: 5))
        #expect(exact.succeeded)
        #expect(text(exact.stdout) == "12345")

        let over = try await ProcessRunner.run(shell("printf '123456'", outputLimit: 5))
        #expect(over.succeeded)
        #expect(text(over.stdout) == "12345")
    }

    @Test func handlesEmptyNonNilStandardInput() async throws {
        let result = try await ProcessRunner.run(shell("wc -c | tr -d ' '", stdin: Data()))
        #expect(result.succeeded)
        #expect(text(result.stdout) == "0\n")
    }

    @Test func runsManyCommandsConcurrently() async throws {
        try await withThrowingTaskGroup(of: (Int, CommandResult).self) { group in
            for index in 0..<40 {
                group.addTask { (index, try await ProcessRunner.run(shell("echo \(index)"))) }
            }
            for try await (index, result) in group {
                #expect(text(result.stdout) == "\(index)\n")
            }
        }
    }
}
