import AppKit
import Foundation
import Testing
import ToolsyShared
@testable import Toolsy

// MARK: - Grouping rules

private func process(_ pid: pid_t, _ path: String, start: UInt64 = 1, responsible: ProcessKey? = nil, runs program: ProgramName? = nil,
                     isToolsys: Bool = false, footprint: UInt64 = 100, cpuTime: UInt64 = 0, energy: UInt64? = nil,
                     isLeftRunning: Bool = false) -> ProcessReading {
    ProcessReading(
        key: ProcessKey(pid: pid, start: start),
        identity: ProcessIdentity(executable: path, bundle: ProcessGrouping.outermostBundle(of: path), responsible: responsible,
                                  isToolsys: isToolsys, program: program, isStartedByLaunchd: !isLeftRunning),
        footprint: footprint, cpuTime: cpuTime, energy: energy, parent: 1
    )
}

/// A Toolsy that has started nothing, so that the children of these tests are programs of the user.
private let elsewhere = ToolsyPresence(pid: 0, dataRoot: URL(filePath: "/nonexistent"))

struct ProcessGroupingTests {
    @Test func theOutermostBundleIsTheApp() {
        #expect(ProcessGrouping.outermostBundle(of: "/Applications/Browser.app/Contents/MacOS/Browser") == "/Applications/Browser.app")
        #expect(ProcessGrouping.outermostBundle(of: "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper")
                == "/Applications/Browser.app")
        #expect(ProcessGrouping.outermostBundle(of: "/usr/bin/clang") == nil)
        // The executable itself is not a bundle, and a name without a path has none.
        #expect(ProcessGrouping.outermostBundle(of: "/tmp/tool.app") == nil)
        #expect(ProcessGrouping.outermostBundle(of: "launchd") == nil)
        #expect(ProcessGrouping.isXPCService("/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"))
        #expect(!ProcessGrouping.isXPCService("/usr/libexec/xpcproxy"))
    }

    @Test func executableNameExtractsLastPathComponent() {
        #expect(ProcessGrouping.executableName(of: "/usr/bin/clang") == "clang")
        #expect(ProcessGrouping.executableName(of: "/Applications/My App.app/Contents/MacOS/My App") == "My App")
        #expect(ProcessGrouping.executableName(of: "/usr/bin/clang///") == "clang")
        #expect(ProcessGrouping.executableName(of: "/") == "/")
        #expect(ProcessGrouping.executableName(of: "///") == "/")
        #expect(ProcessGrouping.executableName(of: "launchd") == "launchd")
        #expect(ProcessGrouping.executableName(of: "") == "")
    }

    @Test func processesGroupIntoApps() {
        let browser = process(10, "/Applications/Browser.app/Contents/MacOS/Browser", footprint: 500)
        let helper = process(11, "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper", footprint: 300)
        let webContent = process(12, "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent.xpc/Contents/MacOS/WebContent",
                                 responsible: browser.key, footprint: 200)
        // Responsible for an app that no longer exists: the pid was reused by another process.
        let orphan = process(13, "/System/Library/XPCServices/Thumbnails.xpc/Contents/MacOS/Thumbnails",
                             responsible: ProcessKey(pid: 20, start: 1), footprint: 50)
        let reused = process(20, "/usr/bin/vim", start: 2, footprint: 5)
        // Started from a terminal, but not part of it.
        let terminal = process(30, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", footprint: 80)
        let compiler = process(31, "/usr/bin/clang", footprint: 700)

        let groups = ProcessGrouping.groups([browser, helper, webContent, orphan, reused, terminal, compiler], previous: [:], elapsed: 1)
        let byKind = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind, $0) })
        #expect(groups.count == 5)
        #expect(byKind[.bundle("/Applications/Browser.app")]?.memory == 1000)
        #expect(byKind[.bundle("/Applications/Browser.app")]?.pids.sorted() == [10, 11, 12])
        #expect(byKind[.bundle("/System/Applications/Utilities/Terminal.app")]?.pids == [30])
        #expect(byKind[.program(ProgramName(name: "clang"), role: .program)]?.memory == 700)
        #expect(byKind[.program(ProgramName(name: "Thumbnails"), role: .system)]?.pids == [13])
        #expect(byKind[.program(ProgramName(name: "vim"), role: .program)]?.pids == [20])
        // An XPC service has the role of its app, not that of the system folder it lies in.
        #expect(byKind[.bundle("/Applications/Browser.app")]?.role == .app)
    }

    @Test func processesOutsideAppsAreGroupedByWhatTheyRun() {
        let vite = ProgramName(name: "vite", interpreter: "node")
        let groups = ProcessGrouping.groups([
            process(1, "/opt/homebrew/bin/node", runs: vite, footprint: 100),
            process(2, "/Users/anna/.nvm/versions/node/v22.1.0/bin/node", runs: vite, footprint: 50),
            process(3, "/opt/homebrew/bin/node", runs: ProgramName(name: "tsserver", interpreter: "node")),
            // A program of the same name that needs no interpreter is another one.
            process(4, "/usr/local/bin/vite"),
            process(5, "/bin/bash", runs: ProgramName(name: "bash")),
            process(6, "/bin/bash", runs: ProgramName(name: "bash"), isToolsys: true),
        ], previous: [:], elapsed: 1)
        let byID = Dictionary(uniqueKeysWithValues: groups.map { (ProcessRules.id(of: $0.kind), $0) })
        #expect(Set(byID.keys) == ["program:node/vite", "program:node/tsserver", "program:vite", "program:bash", "toolsy:bash"])
        #expect(byID["program:node/vite"]?.pids.sorted() == [1, 2])
        #expect(byID["program:node/vite"]?.memory == 150)
        #expect(byID["toolsy:bash"]?.pids == [6], "a mod's shell is never in a group the user can stop")
    }

    @Test func wattsAreTheEnergySinceThePreviousSample() {
        let vite = ProgramName(name: "vite", interpreter: "node")
        let old = process(1, "/node", runs: vite, energy: 5_000_000_000), idle = process(2, "/node", runs: vite, energy: 700)
        let new = process(3, "/node", runs: vite, energy: 900), other = process(4, "/usr/bin/yes", energy: 900)
        let before = [old.key: UInt64(2_000_000_000), idle.key: 700]
        // Three joules in two seconds.
        let groups = ProcessGrouping.groups([old, idle, new, other], previous: [:], elapsed: 1, previousEnergy: before, nanoseconds: 2_000_000_000)
        let byPID = Dictionary(uniqueKeysWithValues: groups.flatMap(\.members).map { ($0.key.pid, $0.power) })
        #expect(byPID == [1: 1.5, 2: 0, 3: nil, 4: nil], "one that was not there before has no reading yet")
        #expect(groups.first { $0.pids.contains(1) }?.power == 1.5)
        #expect(groups.first { $0.pids.contains(4) }?.power == nil, "nil, not 0")
        // A counter that ran backwards, no time in between.
        #expect(ProcessGrouping.power(from: 10, to: 5, nanoseconds: 1) == 0)
        #expect(ProcessGrouping.power(from: 5, to: 10, nanoseconds: 0) == nil)
    }

    @Test func helpersAreLeftRunningOnlyOnceTheirAppIsGone() {
        let app = process(1, "/Applications/Browser.app/Contents/MacOS/Browser")
        let handler = process(2, "/Applications/Browser.app/Contents/Frameworks/Browser.framework/Helpers/crash_handler", isLeftRunning: true)
        let server = process(3, "/opt/homebrew/bin/node", isLeftRunning: true)
        func leftRunning(_ processes: [ProcessReading]) -> [pid_t] {
            ProcessGrouping.groups(processes, previous: [:], elapsed: 1).flatMap(\.members).filter(\.isLeftRunning).map(\.key.pid).sorted()
        }
        #expect(leftRunning([app, handler, server]) == [3])
        #expect(leftRunning([handler, server]) == [2, 3])
    }

    @Test func cpuIsCountedSinceThePreviousSample() {
        let busy = process(1, "/usr/bin/yes", cpuTime: 1_500)
        let started = process(2, "/usr/bin/true", cpuTime: 250)
        let idle = process(3, "/usr/bin/sleep", cpuTime: 40)
        let groups = ProcessGrouping.groups([busy, started, idle], previous: [busy.key: 500, idle.key: 40], elapsed: 1_000)
        let cpu = Dictionary(uniqueKeysWithValues: groups.map { ($0.pids[0], $0.cpu) })
        // One core for the whole interval is 100.
        #expect(cpu == [1: 100, 2: 25, 3: 0])
    }

    @Test func anotherUsersProcessHasCPUButNoMemory() {
        func otherUsers(_ pid: pid_t, _ path: String, cpuTime: UInt64) -> ProcessReading {
            ProcessReading(key: ProcessKey(pid: pid, start: 7), identity: ProcessIdentity(executable: path, isOfAnotherUser: true),
                           footprint: nil, cpuTime: cpuTime)
        }
        let windowServer = otherUsers(415, "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", cpuTime: 300)
        let daemon = otherUsers(900, "/Library/Application Support/Vendor/Agent.app/Contents/MacOS/Agent", cpuTime: 100)
        let groups = ProcessGrouping.groups([windowServer, daemon], previous: [windowServer.key: 100, daemon.key: 100], elapsed: 1_000)
        let byPID = Dictionary(uniqueKeysWithValues: groups.map { ($0.pids[0], $0) })
        #expect(byPID[415]?.kind == .program(ProgramName(name: "WindowServer"), role: .otherUser))
        #expect(byPID[415]?.role == .otherUser)
        #expect(byPID[415]?.memory == nil && byPID[415]?.power == nil && byPID[415]?.cpu == 20)
        #expect(byPID[900]?.kind == .program(ProgramName(name: "Agent"), role: .otherUser), "an entry of its own, not its bundle's")
        // A group's memory is the sum of what could be measured.
        let mixed = ProcessGrouping.groups([process(1, "/usr/bin/a", footprint: 30), process(2, "/usr/bin/b", footprint: 12)],
                                           previous: [:], elapsed: 1)
        #expect(mixed.map(\.memory).sorted { ($0 ?? 0) < ($1 ?? 0) } == [12, 30])
    }

    @Test func aProcessThatWasNotListedBeforeCountsFromItsStart() {
        let listed = process(1, "/usr/bin/a", start: 10, cpuTime: 900)
        let started = process(2, "/usr/bin/b", start: 60, cpuTime: 300)
        // Existed at the previous sample (time 50) but was not listed then: it changed user, or listing raced it.
        let missed = process(3, "/usr/bin/c", start: 40, cpuTime: 5_000)
        let baseline = ProcessGrouping.baseline(of: [listed, started, missed], previous: [listed.key: 400], previousTime: 50)
        #expect(baseline == [listed.key: 400, missed.key: 5_000])
        let cpu = Dictionary(uniqueKeysWithValues: ProcessGrouping.groups([listed, started, missed], previous: baseline, elapsed: 1_000)
            .map { ($0.pids[0], $0.cpu) })
        #expect(cpu == [1: 50, 2: 30, 3: 0])
    }
}

struct PSOutputTests {
    @Test func cpuTimeReadsAsPSPrintsIt() {
        #expect(PSOutput.centiseconds("0:00.00") == 0)
        #expect(PSOutput.centiseconds("0:15.34") == 1_534)
        #expect(PSOutput.centiseconds("3:24.20") == 20_420)
        // Minutes go past 59 without hours.
        #expect(PSOutput.centiseconds("125:03.07") == (125 * 60 + 3) * 100 + 7)
        #expect(PSOutput.centiseconds("1:02:03.04") == (3_723 * 100) + 4)
        #expect(PSOutput.centiseconds("2-01:00:00.50") == (49 * 3_600) * 100 + 50)
        for damaged in ["", "15.34", "0:15", "0:15,34", "0:15.3", "a:15.34", "0:1x.00", "1:2:3:04.00", "x-01:00:00.00", "0:-1.00"] {
            #expect(PSOutput.centiseconds(Substring(damaged)) == nil, "\(damaged)")
        }
    }

    @Test func centisecondsRejectsOverflowAndMalformedInputs() {
        // Overflow in individual fields or in the combined centiseconds calculation.
        let overflows = [
            "18446744073709551616-00:00:00.00",
            "18446744073709551615-00:00:00.00",
            "2135039823347-00:00:00.00",
            "999999999999999999:00.00",
            "0:999999999999999999.00",
            "18446744073709551615:00:00.00",
        ]
        for field in overflows {
            #expect(PSOutput.centiseconds(Substring(field)) == nil, "overflow: \(field)")
        }
        // Largest valid UInt64 centisecond value: 2135039823346 days, 0 hours, 12 minutes, 43.15 seconds?
        // Verify a huge non-overflowing value parses accurately.
        #expect(PSOutput.centiseconds("1000000-23:59:59.99") == ((1_000_000 * 24 + 23) * 3_600 + 59 * 60 + 59) * 100 + 99)

        let malformed = [
            "-01:00:00.00",
            "1-2-01:00:00.00",
            "0:15.345",
            "0:15.",
            "0:.34",
            ":15.34",
            "1::03.04",
            "0:15.3a",
            "0:+15.34",
            "0:15.34 ",
            " 0:15.34",
            "0:15.34.00",
            "1-05.00",
        ]
        for field in malformed {
            #expect(PSOutput.centiseconds(Substring(field)) == nil, "malformed: \(field)")
        }
    }

    @Test func linesAreReadAndDamagedOnesSkipped() {
        // Right-aligned columns, as `ps` prints them, then lines that are not a process.
        let output = ["    1   0:15.34", "  415   3:24.20", "73374   0:00.00", "  PID TIME", "  588 0:04.24 extra", "  739", ""]
            .joined(separator: "\n")
        #expect(PSOutput.lines(output) == [
            PSOutput.Line(pid: 1, centiseconds: 1_534),
            PSOutput.Line(pid: 415, centiseconds: 20_420),
            PSOutput.Line(pid: 73_374, centiseconds: 0),
        ])
    }
}

// MARK: - Real processes

/// A child process for the duration of a test; killed (by pid, it is ours) when the test ends.
private final class Child {
    let process = Process()

    init(_ executable: String, _ arguments: [String]) throws {
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    var pid: pid_t { process.processIdentifier }

    deinit {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

private func group(containing pid: pid_t, in groups: [ProcessGroupReading]?) -> ProcessGroupReading? {
    groups?.first { $0.pids.contains(pid) }
}

private func member(_ pid: pid_t, in groups: [ProcessGroupReading]?) -> ProcessMember? {
    group(containing: pid, in: groups)?.members.first { $0.key.pid == pid }
}

private func waitUntil(_ what: String, within timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting for \(what)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}

struct ProcessSamplerTests {
    @Test func aBusyLoopUsesOneCore() async throws {
        let busy = try Child("/usr/bin/yes", [])
        try await waitUntil("the busy loop to start running") {
            guard let info = Self.usage(of: busy.pid) else { return false }
            return info.ri_user_time + info.ri_system_time > 0
        }
        let sampler = ProcessSampler(toolsy: elsewhere)
        let beforeInfo = try #require(Self.usage(of: busy.pid))
        let beforeTime = mach_absolute_time()
        #expect(await sampler.sample(startingOver: true) == nil)
        try await Task.sleep(for: .seconds(1))
        let groups = await sampler.sample()
        let found = try #require(member(busy.pid, in: groups))
        let afterTime = mach_absolute_time()
        let afterInfo = try #require(Self.usage(of: busy.pid))
        let beforeCPU = beforeInfo.ri_user_time + beforeInfo.ri_system_time
        let afterCPU = afterInfo.ri_user_time + afterInfo.ri_system_time
        let elapsed = afterTime > beforeTime ? afterTime - beforeTime : 1
        let expectedCPU = Double(afterCPU > beforeCPU ? afterCPU - beforeCPU : 0) / Double(elapsed) * 100
        #expect(found.cpu > 10 && abs(found.cpu - expectedCPU) < 15, "\(found.cpu) vs expected \(expectedCPU)")
        #expect(group(containing: busy.pid, in: groups)?.kind == .program(ProgramName(name: "yes"), role: .program))
        #expect(found.key == ProcessKey(pid: busy.pid, start: try #require(Self.start(of: busy.pid))))
        #expect(found.executable == "/usr/bin/yes" && found.shortName == "yes" && found.parent == getpid())
        #expect(!found.isLeftRunning)
        let started = try #require(found.started)
        #expect(started <= .now && started > Date(timeIntervalSinceNow: -60))
        // What a busy core takes, on a Mac that tells: nil on one that does not, never 0.
        #expect(ProcessSampler.tellsEnergy == (found.power != nil))
        if let power = found.power { #expect(power > 0.01 && power < 50, "\(power) W") }
    }

    @Test func aProcessThatTurnsIntoAnotherProgramIsNamedAgain() async throws {
        let shell = try ChildShell("read line; exec /bin/sleep 30")
        let sampler = ProcessSampler(toolsy: elsewhere)
        _ = await sampler.sample(startingOver: true)
        let before = group(containing: shell.pid, in: await sampler.sample())
        #expect(before?.kind == .program(ProgramName(name: "bash"), role: .program))
        let key = try #require(ProcessSampler.key(of: shell.pid))
        shell.goOn()
        try await waitUntil("the shell to turn into sleep") { ProcessFacts(of: shell.pid)?.shortName == "sleep" }
        #expect(ProcessSampler.key(of: shell.pid) == key, "neither pid nor start time tells")
        let after = group(containing: shell.pid, in: await sampler.sample())
        #expect(after?.kind == .program(ProgramName(name: "sleep"), role: .program))
    }

    @Test func aProgramWhoseStarterIsGoneIsLeftRunning() async throws {
        let shell = try ChildShell("/bin/sleep 30 & echo $!; read line")
        let orphan = try shell.child()
        let sampler = ProcessSampler(toolsy: elsewhere)
        _ = await sampler.sample(startingOver: true)
        let before = try #require(member(orphan, in: await sampler.sample()))
        #expect(before.parent == shell.pid && !before.isLeftRunning)
        shell.goOn()
        try await waitUntil("the shell to end") { ProcessFacts(of: orphan)?.parent == 1 && ProcessFacts(of: orphan)?.shortName == "sleep" }
        let after = try #require(member(orphan, in: await sampler.sample()))
        #expect(after.isLeftRunning && after.key == before.key)
        // Found by a Toolsy that was started later just as well.
        let later = ProcessSampler(toolsy: elsewhere)
        _ = await later.sample(startingOver: true)
        #expect(try #require(member(orphan, in: await later.sample())).isLeftRunning)
    }

    @Test func whatToolsyStartsIsNeverTheUsersToStop() async throws {
        // This process stands in for Toolsy, and the shell for a mod's command.
        let shell = try ChildShell("/bin/sleep 30 & echo $!; read line")
        let grandchild = try shell.child()
        let sampler = ProcessSampler()
        _ = await sampler.sample(startingOver: true)
        let groups = await sampler.sample()
        for pid in [getpid(), shell.pid, grandchild] { #expect(group(containing: pid, in: groups)?.role == .toolsy) }
        shell.goOn()
        try await waitUntil("the shell to end") { ProcessFacts(of: grandchild)?.parent == 1 }
        #expect(group(containing: grandchild, in: await sampler.sample())?.role == .toolsy, "still, with its parent gone")
        #expect(member(grandchild, in: await sampler.sample())?.isLeftRunning == false)
    }

    @Test func whatWorksInToolsysFolderIsToolsysEvenAfterItsToolsyIsGone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ToolsyData-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "Mods/vpn"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mod = folder.appending(path: "Mods/vpn").path(percentEncoded: false)
        let shell = try ChildShell("cd '\(mod)'; /bin/sleep 30 & echo $!")
        let orphan = try shell.child()
        try await waitUntil("the shell to end") { ProcessFacts(of: orphan)?.parent == 1 && ProcessFacts(of: orphan)?.shortName == "sleep" }
        let sampler = ProcessSampler(toolsy: ToolsyPresence(pid: 0, dataRoot: folder))
        _ = await sampler.sample(startingOver: true)
        #expect(group(containing: orphan, in: await sampler.sample())?.role == .toolsy)
    }

    @Test func memoryIsWhatTopShows() async throws {
        // Touches at least 300 MB of its own memory, then waits.
        let holder = try Child("/usr/bin/perl", ["-e", "$x = 'a' x 300_000_000; sleep 30"])
        let sampler = ProcessSampler()
        _ = await sampler.sample(startingOver: true)
        // Until perl is done building the string (it copies it once) and sleeps.
        var last: UInt64 = 0
        try await waitUntil("the allocation") {
            let now = Self.footprint(of: holder.pid) ?? 0
            defer { last = now }
            return now > 300_000_000 && now == last
        }
        let found = try #require(member(holder.pid, in: await sampler.sample()))
        let memory = try #require(found.memory)
        #expect(memory > 300_000_000)
        // top's MEM column is the physical footprint too, as Activity Monitor's Memory column.
        let top = try #require(try await Self.topMemory(of: holder.pid))
        #expect(abs(Double(memory) - Double(top)) < Double(top) * 0.02, "\(memory) vs \(top)")
    }

    @Test func otherUsersAreListedOnlyWhenAskedFor() async throws {
        let sampler = ProcessSampler()
        _ = await sampler.sample(startingOver: true)
        let groups = try #require(await sampler.sample())
        #expect(group(containing: getpid(), in: groups) != nil)
        // launchd runs as root.
        #expect(group(containing: 1, in: groups) == nil)

        // Their CPU use is the change between two listings: the first one in a row only starts them.
        #expect(group(containing: 1, in: await sampler.sample(includingOtherUsers: true)) == nil)
        try await Task.sleep(for: .milliseconds(200))
        let withOthers = try #require(await sampler.sample(includingOtherUsers: true))
        let launchd = try #require(group(containing: 1, in: withOthers))
        #expect(launchd.kind == .program(ProgramName(name: "launchd"), role: .otherUser))
        #expect(launchd.members.first { $0.key.pid == 1 }?.executable == "/sbin/launchd")
        #expect(launchd.memory == nil && launchd.power == nil, "only root can measure it")
        #expect(launchd.cpu >= 0 && launchd.cpu < 800)
        #expect(group(containing: getpid(), in: withOthers)?.memory != nil)
        // `ps`, which lists them, is not among them.
        #expect(!withOthers.flatMap(\.members).contains { $0.executable == "/bin/ps" && $0.parent == getpid() })
        // Without asking again they are gone.
        #expect(group(containing: 1, in: await sampler.sample()) == nil)
    }

    @Test func aBusyProcessOfAnotherUserIsMeasured() async throws {
        // `/usr/bin/top` is setuid root: a process of another user that this test can start. It reads every
        // process once a second, ten times, and exits: nobody else could end it, and beside other tests the two samples below
        // can take a few seconds.
        let top = try Child("/usr/bin/top", ["-l", "10", "-s", "1", "-stats", "pid"])
        let sampler = ProcessSampler()
        _ = await sampler.sample(startingOver: true, includingOtherUsers: true)
        try await Task.sleep(for: .milliseconds(1_500))
        let groups = try #require(await sampler.sample(includingOtherUsers: true))
        let found = try #require(member(top.pid, in: groups), "top runs as root, so only `ps` lists it")
        #expect(group(containing: top.pid, in: groups)?.kind == .program(ProgramName(name: "top"), role: .otherUser))
        #expect(found.key == ProcessKey(pid: top.pid, start: try #require(Self.kernelStart(of: top.pid))) && found.executable == "/usr/bin/top")
        #expect(found.memory == nil)
        #expect(found.cpu > 0, "\(found.cpu)")
    }

    /// `top -l 1 -pid <pid> -stats mem` in bytes; top prints binary units such as `574M`.
    private static func topMemory(of pid: pid_t) async throws -> UInt64? {
        let result = try await ProcessRunner.run(ProcessRunner.Request(
            executable: URL(filePath: "/usr/bin/top"), arguments: ["-l", "1", "-pid", "\(pid)", "-stats", "mem"], timeout: 10
        ))
        let lastLine = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").last ?? ""
        guard let match = lastLine.firstMatch(of: /([0-9]+)([BKMG])/), let number = UInt64(match.1) else { return nil }
        let shift: UInt64 = ["B": 0, "K": 10, "M": 20, "G": 30][String(match.2)] ?? 0
        return number << shift
    }

    private static func start(of pid: pid_t) -> UInt64? {
        usage(of: pid)?.ri_proc_start_abstime
    }

    /// The start of any process, in microseconds since 1970, as the kernel's table of processes tells it.
    private static func kernelStart(of pid: pid_t) -> UInt64? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }

    private static func footprint(of pid: pid_t) -> UInt64? {
        usage(of: pid)?.ri_phys_footprint
    }

    private static func usage(of pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? info : nil
    }
}

@MainActor
struct ProcessMonitorTests {
    @Test func samplesWhileSomethingWantsIt() async throws {
        let panel = PanelState()
        let monitor = ProcessMonitor(panel: panel, interval: 0.2)
        var handedOn: [[ProcessGroup.ID]] = []
        monitor.addSampleHandler { handedOn.append($0.map(\.id)) }
        monitor.start(for: .memory)
        monitor.start(for: .memory)
        try await Task.sleep(for: .milliseconds(300))
        // Nothing while the panel is closed.
        #expect(!monitor.isSampling && monitor.groups.isEmpty)
        panel.setVisible(true)
        try await waitUntil("the first groups") { !monitor.groups.isEmpty }
        #expect(handedOn.last == monitor.groups.map(\.id))
        #expect(monitor.groups.allSatisfy { $0.processCount > 0 })
        #expect(Set(monitor.groups.map(\.id)).count == monitor.groups.count)
        #expect(ProcessSampler.tellsEnergy == monitor.groups.contains { $0.power != nil })

        monitor.stop(for: .memory)
        #expect(monitor.isSampling)
        // Closing the panel stops it although views still want it; opening it again resumes.
        panel.setVisible(false)
        #expect(!monitor.isSampling)
        let last = monitor.groups
        try await Task.sleep(for: .milliseconds(600))
        // The last groups are kept, and no further sample replaces them.
        #expect(monitor.groups.map(\.id) == last.map(\.id))
        #expect(monitor.groups.map(\.memory) == last.map(\.memory))
        panel.setVisible(true)
        #expect(monitor.isSampling)
        monitor.stop(for: .memory)
        #expect(!monitor.isSampling)
    }

    @Test func otherUsersAreRankedByCPUOnlyWhileACPUListWantsThem() async throws {
        let panel = PanelState()
        panel.setVisible(true)
        let monitor = ProcessMonitor(panel: panel, interval: 0.2)
        monitor.start(for: .memory)
        try await waitUntil("the first groups") { !monitor.groups.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        #expect(monitor.groups.allSatisfy { $0.memory != nil }, "a memory list alone lists only the user's processes")

        monitor.start(for: .cpu)
        try await waitUntil("other users' processes") { monitor.groups.contains { $0.memory == nil } }
        let others = monitor.groups.filter { $0.memory == nil }
        #expect(others.contains { $0.name == "launchd" })
        for other in others {
            #expect(!other.canQuit && other.applicationPID == nil, "\(other.name)")
            #expect(ProcessMonitor.application(of: other) == nil && other.ending == nil)
        }
        // Memory ranks only what could be measured; CPU ranks everyone.
        #expect(ProcessMeasure.memory.ranked(monitor.groups).allSatisfy { $0.memory != nil })
        #expect(ProcessMeasure.cpu.ranked(monitor.groups).count == monitor.groups.count)

        monitor.stop(for: .cpu)
        try await waitUntil("the user's processes alone") { monitor.groups.allSatisfy { $0.memory != nil } }
        monitor.stop(for: .memory)
        #expect(!monitor.isSampling)
    }

    @Test func aCPUListTakingOverFromAMemoryListHasOtherUsersAtOnce() async throws {
        let panel = PanelState()
        panel.setVisible(true)
        // So long that only starting over can list other users within the test.
        let monitor = ProcessMonitor(panel: panel, interval: 600)
        monitor.start(for: .memory)
        defer { monitor.stop(for: .memory) }
        try await waitUntil("the first groups") { !monitor.groups.isEmpty }
        // One detail replaces the other: the new list appears before the old one is gone.
        monitor.start(for: .cpu)
        defer { monitor.stop(for: .cpu) }
        try await waitUntil("other users' processes") { monitor.groups.contains { $0.memory == nil } }
    }

    /// Quits only an app this test started: `osascript` turned into a regular app without a window.
    @Test func quitsARegularAppByAsking() async throws {
        let app = try Child("/usr/bin/osascript", ["-l", "JavaScript", "-e",
            "ObjC.import('AppKit'); $.NSApplication.sharedApplication.setActivationPolicy($.NSApplicationActivationPolicyRegular); $.NSApp.run"])
        let panel = PanelState()
        panel.setVisible(true)
        let monitor = ProcessMonitor(panel: panel, interval: 0.2, toolsy: elsewhere)
        monitor.start(for: .memory)
        defer { monitor.stop(for: .memory) }
        try await waitUntil("the app's group") {
            monitor.groups.contains { $0.applicationPID == app.pid && $0.canQuit }
        }
        // An app that is still starting cannot be asked yet.
        try await waitUntil("the app to have started") { NSRunningApplication(processIdentifier: app.pid)?.isFinishedLaunching == true }
        let group = try #require(monitor.groups.first { $0.applicationPID == app.pid })
        #expect(group.name == "osascript" && group.ending == .quit)
        #expect(group.icon != nil)
        let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyQuit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let control = ProcessControl(dataRoot: root)
        // A group sampled from an earlier holder of this pid is another app: nothing is asked of this one.
        var stale = group
        stale.members = [ProcessMember(key: ProcessKey(pid: app.pid, start: 1), executable: "/usr/bin/osascript", parent: 1, cpu: 0)]
        #expect(!control.quit(stale))
        stale.members = []
        #expect(!control.quit(stale), "a group without processes proves nothing")
        let renamed = ProcessGroup(id: "/Applications/Other.app", name: "Other", icon: nil, memory: 0, cpu: 0, processCount: 1,
                                   canQuit: true, applicationPID: app.pid)
        #expect(!control.quit(renamed))
        #expect(app.process.isRunning)

        #expect(control.quit(group))
        try await waitUntil("the app to quit") { !app.process.isRunning }
        #expect(app.process.terminationReason == .exit)
    }

    @Test func aGroupIsDescribedInFull() throws {
        let vite = ProgramName(name: "vite", interpreter: "node")
        func member(_ pid: pid_t, memory: UInt64) -> ProcessMember {
            ProcessMember(key: ProcessKey(pid: pid, start: 1), executable: "/opt/homebrew/bin/node", parent: 1, memory: memory, cpu: 10, power: 0.5)
        }
        var reading = ProcessGroupReading(kind: .program(vite, role: .program), role: .program)
        // Pids no process can have, so that none of this Mac's applications is taken for them.
        for process in [member(.max - 1, memory: 10), member(.max - 2, memory: 30), member(.max - 3, memory: 20)] { reading.add(process) }
        let monitor = ProcessMonitor(panel: PanelState(), toolsy: elsewhere)
        let group = try #require(monitor.describe([reading]).first)
        #expect(group.id == "program:node/vite" && group.name == "vite" && group.interpreter == "node" && group.role == .program)
        #expect(group.memory == 60 && group.cpu == 30 && group.power == 1.5 && group.processCount == 3)
        #expect(group.members.map(\.memory) == [30, 20, 10], "the one holding the most memory first")
        #expect(!group.canQuit && group.applicationPID == nil && group.icon == nil)
    }

    @Test func aBundleIsNamedForItsOwnAppNotForOneNestedInIt() {
        typealias App = (bundle: String?, regular: Bool)
        let xcode: App = ("/Applications/Xcode.app", true)
        let simulator: App = ("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app", true)
        let agent: App = ("/Applications/Xcode.app", false)
        func owner(_ candidates: [App]) -> App? {
            ProcessMonitor.owner(ofBundle: "/Applications/Xcode.app", among: candidates, bundlePath: \.bundle, isRegular: \.regular)
        }
        // The newest process comes first in a sample, and Simulator was started after Xcode.
        #expect(owner([simulator, xcode])?.bundle == xcode.bundle)
        #expect(owner([simulator]) == nil, "only the nested app runs: the group has a name from its bundle and no Quit")
        #expect(owner([agent, xcode])?.regular == true, "the app with a Dock icon, not its background twin")
        #expect(owner([agent])?.regular == false)
        #expect(owner([]) == nil)
    }

    @Test func appsAreNamedWithoutTheirExtension() throws {
        // Finder shows the extension when it is set to show them all, as it is on some Macs.
        let folder = FileManager.default.temporaryDirectory.appending(path: "toolsy-names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appending(path: "Sample Tool.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(ProcessMonitor.bundleName(atPath: app.path(percentEncoded: false)) == "Sample Tool")
        #expect(!ProcessMonitor.bundleName(atPath: "/System/Applications/Calculator.app").lowercased().hasSuffix(".app"))
    }

    @Test func nothingElseCanBeQuit() async throws {
        let panel = PanelState()
        panel.setVisible(true)
        let monitor = ProcessMonitor(panel: panel, interval: 0.2)
        monitor.start(for: .memory)
        defer { monitor.stop(for: .memory) }
        try await waitUntil("the first groups") { !monitor.groups.isEmpty }
        // Only looked at: these are the programs of whoever runs the tests.
        for group in monitor.groups where !group.canQuit && group.role != .toolsy {
            #expect(ProcessMonitor.application(of: group).map(ProcessMonitor.canQuit) != true, "\(group.id)")
        }
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        #expect(finder.map(ProcessMonitor.canQuit) != true)
        #expect(!ProcessMonitor.canQuit(.current))
    }
}
