import AppKit
import Foundation
import IOKit.pwr_mgt
import Observation
import Testing
@testable import Toolsy

private let overloaded = OverloadPolicy.Vitals(busy: 1, load: 61)
private let calm = OverloadPolicy.Vitals(busy: 0.2, load: 2)

private func program(_ id: String, _ members: [ProcessMember] = []) -> ProcessGroup {
    ProcessGroup(id: id, name: id.capitalized, icon: nil, memory: nil, cpu: 0, processCount: max(members.count, 1), canQuit: false,
                 applicationPID: nil, role: .program, members: members)
}

private func member(_ key: ProcessKey) -> ProcessMember {
    ProcessMember(key: key, executable: "/usr/local/bin/node", parent: 1, started: nil, memory: nil, cpu: 0, power: nil)
}

/// Stands in for `ProcessControl`: touches no process, and remembers what is slowed down.
@Observable
private final class FakeSlowing: ProcessSlowing {
    private(set) var slowed: [SlowedProgram] = []
    var refused: Set<String> = []
    private(set) var calls: [String] = []
    private(set) var samples = 0

    func slowDown(_ group: ProcessGroup, because reason: SlowReason) -> Bool {
        calls.append("slow \(group.id)")
        guard !refused.contains(group.id) else { return false }
        if !slowed.contains(where: { $0.id == group.id }) {
            slowed.append(SlowedProgram(id: group.id, name: group.name, reason: reason, since: .now))
        }
        return true
    }

    func restore(_ id: ProcessGroup.ID) {
        calls.append("restore \(id)")
        slowed.removeAll { $0.id == id }
    }

    func follow(_ groups: [ProcessGroup]) {
        samples += 1
        let still = slowed.filter { program in groups.contains { $0.id == program.id } }
        if still != slowed { slowed = still }
    }

    /// Every process of it that was slowed down has ended.
    func end(_ id: ProcessGroup.ID) {
        slowed.removeAll { $0.id == id }
    }
}

/// A Mac the test makes up. A sample can be held back, as one on an overloaded Mac takes its time.
private final class FakeSensor: LoadSensing {
    var now = calm
    /// What each program wants at full speed; what is slowed down gives way.
    var wanted: [String: Double] = [:]
    /// Changes when the processes of the programs are others.
    var generation: UInt64 = 1
    var isHeldBack = false
    private(set) var checks = 0
    /// `startingOver` of every sample.
    private(set) var samples: [Bool] = []
    private var held: CheckedContinuation<Void, Never>?
    private let slowing: FakeSlowing

    init(slowing: FakeSlowing) {
        self.slowing = slowing
    }

    func vitals(startingOver: Bool) -> OverloadPolicy.Vitals? {
        guard !startingOver else { return nil }
        checks += 1
        return now
    }

    func sample(startingOver: Bool) async -> LoadSample? {
        samples.append(startingOver)
        if isHeldBack { await withCheckedContinuation { held = $0 } }
        guard !startingOver else { return nil }
        let slowed = Set(slowing.slowed.map(\.id)), processes: Set = [ProcessKey(pid: 1, start: generation)]
        return LoadSample(
            programs: wanted.map { id, wanted in
                slowed.contains(id)
                    ? OverloadPolicy.Program(id: id, yielding: wanted, processes: processes)
                    : OverloadPolicy.Program(id: id, cpu: wanted / 6, wanted: wanted, processes: processes)
            },
            groups: wanted.keys.map { program($0) })
    }

    var isWaiting: Bool { held != nil }

    func goOn() {
        held?.resume()
        held = nil
    }
}

private final class GuardFixture {
    let file = FileManager.default.temporaryDirectory.appending(path: "ToolsyOverload-\(UUID().uuidString)/Settings.json")
    let settings: AppSettings
    let slowing = FakeSlowing()
    let sensor: FakeSensor
    let center = NotificationCenter()
    let activity: AppActivity
    let overload: OverloadGuard
    var isThere = true
    private(set) var time = Date(timeIntervalSinceReferenceDate: 0)
    private(set) var notified: [String] = []
    private(set) var permissionQueries = 0

    init(on: Bool = true, interval: TimeInterval = 3600) {
        let settings = AppSettings(file: file)
        settings.overloadProtection = on
        self.settings = settings
        sensor = FakeSensor(slowing: slowing)
        var fixture: GuardFixture?
        activity = AppActivity(center: center, frontmost: { nil }, isDisplayAwake: { fixture?.isThere ?? true },
                               isSessionInFront: { true })
        overload = OverloadGuard(settings: settings, slowing: slowing, sensor: sensor, activity: activity, cores: 10,
                                 interval: interval, now: { fixture?.time ?? .distantPast },
                                 askToNotify: { fixture?.permissionQueries += 1 },
                                 notify: { _, body in fixture?.notified.append(body) })
        fixture = self
        cleanUp = { fixture = nil }
    }

    private var cleanUp: () -> Void = {}

    func start() {
        activity.start()
        overload.start()
    }

    /// `count` checks, ten seconds apart.
    func check(_ count: Int = 1) async {
        for _ in 0..<count {
            time += 10
            await overload.check()
        }
    }

    func waitForTheHeldBackSample() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !sensor.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        try #require(sensor.isWaiting)
    }

    /// An overload, eased: node is slowed down.
    func ease() async {
        sensor.wanted = ["node": 40, "vite": 5]
        sensor.now = overloaded
        await check(2)
        #expect(slowing.slowed.map(\.id) == ["node"])
    }

    func end() {
        overload.stop()
        cleanUp()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())  // best effort: a temporary folder
    }
}

struct OverloadGuardTests {
    @Test func itIsOffByDefaultAndNothingRuns() async {
        let fixture = GuardFixture(on: false)
        #expect(!AppSettings(file: fixture.file).overloadProtection)
        fixture.start()
        fixture.sensor.now = overloaded
        await fixture.check(5)
        #expect(!fixture.overload.isWatching)
        #expect(fixture.overload.status == .off)
        #expect(fixture.sensor.checks == 0 && fixture.sensor.samples.isEmpty)
        fixture.end()
    }

    @Test func switchingItOnIsSavedAndAsksForPermissionToNotify() {
        let fixture = GuardFixture(on: false)
        fixture.start()
        fixture.overload.set(on: true)
        #expect(fixture.overload.isWatching)
        #expect(fixture.overload.status == .watching)
        #expect(fixture.permissionQueries == 1)
        #expect(AppSettings(file: fixture.file).overloadProtection)
        fixture.overload.set(on: false)
        #expect(!fixture.overload.isWatching)
        #expect(fixture.overload.status == .off)
        #expect(fixture.permissionQueries == 1, "switching off asks nothing")
        #expect(!AppSettings(file: fixture.file).overloadProtection)
        fixture.end()
    }

    @Test func whileNothingIsWrongOnlyTheVitalsAreRead() async {
        let fixture = GuardFixture()
        fixture.start()
        fixture.sensor.wanted = ["node": 9]
        fixture.sensor.now = OverloadPolicy.Vitals(busy: 1, load: 13)
        await fixture.check(100)
        #expect(fixture.sensor.checks == 100)
        #expect(fixture.sensor.samples.isEmpty)
        #expect(fixture.overload.status == .watching)
        fixture.end()
    }

    @Test func anOverloadIsEasedToldAndUndone() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        #expect(fixture.sensor.samples == [true, false], "the first sample only records where to measure from")
        #expect(fixture.overload.status == .easing(since: fixture.time, programs: fixture.slowing.slowed))
        _ = fixture.slowing.slowDown(program("clang"), because: .user)
        #expect(fixture.overload.status == .easing(since: fixture.time, programs: fixture.slowing.slowed.dropLast()),
                "what the user slowed down is not the protection’s")
        fixture.slowing.restore("clang")
        #expect(fixture.notified.count == 1)
        #expect(fixture.notified.first?.contains("Node") == true)

        fixture.sensor.wanted["node"] = 0.1
        fixture.sensor.now = calm
        await fixture.check(4)
        #expect(fixture.slowing.slowed.isEmpty)
        #expect(fixture.overload.status == .watching)
        let samples = fixture.sensor.samples.count
        await fixture.check(10)
        #expect(fixture.sensor.samples.count == samples)
        // The next overload begins with a baseline of its own.
        fixture.sensor.now = overloaded
        await fixture.check()
        #expect(fixture.sensor.samples.last == true)
        #expect(fixture.notified.count == 1)
        fixture.end()
    }

    @Test func aProgramThatEndsWhileItIsSlowIsForgotten() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        fixture.sensor.wanted["node"] = nil
        fixture.sensor.now = calm
        await fixture.check()
        #expect(fixture.slowing.slowed.isEmpty)
        #expect(fixture.overload.status == .watching)
        #expect(fixture.slowing.calls == ["slow node"], "there is nothing to bring back")
        fixture.end()
    }

    /// The compilers that were slowed down have ended, and the build goes on with others.
    @Test func theNextProcessesOfASlowedProgramAreSlowedDownToo() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        let since = fixture.time
        fixture.slowing.end("node")
        fixture.sensor.generation += 1
        await fixture.check()
        #expect(fixture.slowing.slowed.map(\.id) == ["node"])
        #expect(fixture.overload.status == .easing(since: since, programs: fixture.slowing.slowed))
        #expect(fixture.notified.count == 1, "it is one story")
        fixture.end()
    }

    @Test func switchingOffQuittingAndLeavingBringEverythingBackAtOnce() async {
        let ends: [(String, (GuardFixture) -> Void)] = [
            ("switched off", { $0.overload.set(on: false) }),
            ("Toolsy quits", { $0.overload.stop() }),
            ("the displays sleep", { $0.center.post(name: NSWorkspace.screensDidSleepNotification, object: nil) }),
            ("the Mac sleeps", { $0.center.post(name: NSWorkspace.willSleepNotification, object: nil) }),
            ("another user comes", { $0.center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil) }),
        ]
        for (what, end) in ends {
            let fixture = GuardFixture()
            fixture.start()
            await fixture.ease()
            _ = fixture.slowing.slowDown(program("vite"), because: .user)
            end(fixture)
            #expect(fixture.slowing.slowed.map(\.id) == ["vite"], "\(what): what the user slowed down stays slow")
            #expect(!fixture.overload.isWatching, "\(what)")
            let samples = fixture.sensor.samples.count
            await fixture.check(3)
            #expect(fixture.sensor.samples.count == samples, "\(what): nothing runs")
            fixture.end()
        }
    }

    @Test func comingBackStartsOver() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        fixture.center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        fixture.isThere = false
        fixture.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!fixture.overload.isWatching, "the displays are still dark")
        fixture.isThere = true
        fixture.center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(fixture.overload.isWatching)
        await fixture.check()
        #expect(fixture.slowing.slowed.isEmpty)
        #expect(fixture.sensor.samples.last == true)
        await fixture.check()
        #expect(fixture.slowing.slowed.map(\.id) == ["node"])
        #expect(fixture.notified.count == 1, "told a minute ago")
        fixture.end()
    }

    @Test func itWaitsForSomebodyToBeThere() {
        let fixture = GuardFixture()
        fixture.isThere = false
        fixture.start()
        #expect(!fixture.overload.isWatching)
        fixture.center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(fixture.overload.isWatching)
        fixture.end()
    }

    /// Between asking for a sample and having it, the user may switch the protection off, or off and on again.
    @Test(arguments: [false, true])
    func aSampleThatComesTooLateChangesNothing(_ isOnAgain: Bool) async throws {
        let fixture = GuardFixture()
        fixture.start()
        fixture.sensor.wanted = ["node": 40]
        fixture.sensor.now = overloaded
        await fixture.check()
        fixture.sensor.isHeldBack = true
        let check = Task { await fixture.check() }
        try await fixture.waitForTheHeldBackSample()
        fixture.overload.set(on: false)
        if isOnAgain { fixture.overload.set(on: true) }
        fixture.sensor.isHeldBack = false
        fixture.sensor.goOn()
        await check.value
        #expect(fixture.slowing.calls.isEmpty && fixture.slowing.samples == 0)
        #expect(fixture.overload.isWatching == isOnAgain)
        fixture.end()
    }

    @Test func aProgramThatCannotBeSlowedDownIsNotNamed() async {
        let fixture = GuardFixture()
        fixture.start()
        fixture.slowing.refused = ["node"]
        fixture.sensor.wanted = ["node": 40, "claude": 15]
        fixture.sensor.now = overloaded
        await fixture.check(2)
        #expect(fixture.slowing.slowed.isEmpty)
        #expect(fixture.overload.status == .watching)
        #expect(fixture.notified.isEmpty)
        await fixture.check()
        #expect(fixture.slowing.slowed.map(\.id) == ["claude"])
        #expect(fixture.notified.count == 1)
        #expect(fixture.notified.first?.contains("Node") == false)
        fixture.end()
    }

    @Test func whatTheUserBringsBackIsLeftAlone() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        fixture.slowing.restore("node")
        #expect(fixture.overload.status == .watching, "at once, not at the next check")
        await fixture.check(30)
        #expect(!fixture.slowing.slowed.contains { $0.id == "node" })
        fixture.end()
    }

    @Test func neverSlowThisDown() async {
        let fixture = GuardFixture()
        fixture.start()
        await fixture.ease()
        fixture.overload.protect("node", name: "Node")
        fixture.overload.protect("node", name: "Node")
        #expect(fixture.slowing.slowed.isEmpty)
        #expect(fixture.overload.protected == [ProtectedProgram(id: "node", name: "Node")])
        #expect(AppSettings(file: fixture.file).neverSlowDown == [ProtectedProgram(id: "node", name: "Node")])
        // Not even once the Mac has been calm and what the user did is forgotten.
        fixture.sensor.now = calm
        await fixture.check(70)
        fixture.sensor.now = overloaded
        await fixture.check(10)
        #expect(!fixture.slowing.slowed.contains { $0.id == "node" })

        fixture.overload.unprotect("node")
        #expect(fixture.overload.protected.isEmpty)
        await fixture.check(2)
        #expect(fixture.slowing.slowed.map(\.id) == ["node"])
        fixture.end()
    }

    @Test func protectingAProgramTheUserSlowedDownLeavesItSlow() {
        let fixture = GuardFixture()
        fixture.start()
        _ = fixture.slowing.slowDown(program("node"), because: .user)
        fixture.overload.protect("node", name: "Node")
        #expect(fixture.slowing.slowed.map(\.id) == ["node"])
        fixture.end()
    }

    @Test func whatAnEarlierRunLeftSlowIsBroughtBackWhenWatchingBegins() {
        let fixture = GuardFixture()
        for (id, reason) in [("node", SlowReason.overload), ("vite", .user)] {
            _ = fixture.slowing.slowDown(program(id), because: reason)
        }
        fixture.start()
        #expect(fixture.slowing.slowed.map(\.id) == ["vite"])
        fixture.end()
    }

    @Test func thePageHearsOfEveryChange() async {
        let fixture = GuardFixture()
        fixture.start()
        fixture.sensor.wanted = ["node": 40]
        fixture.sensor.now = overloaded
        func changes(_ act: () async -> Void) async -> Bool {
            var isTold = false
            withObservationTracking { _ = fixture.overload.status } onChange: { MainActor.assumeIsolated { isTold = true } }
            await act()
            return isTold
        }
        #expect(await changes { await fixture.check(2) })
        #expect(await !changes { await fixture.check(5) }, "nothing has changed")
        #expect(await changes { fixture.slowing.restore("node") })
        #expect(await changes { fixture.overload.set(on: false) })
        fixture.end()
    }

    // The two tests with the timer have it run some hundred times faster than the real one.

    @Test func itLooksAgainAndAgainUntilItStops() async throws {
        let fixture = GuardFixture(interval: 0.02)
        fixture.start()
        let deadline = ContinuousClock.now + .seconds(20)
        while fixture.sensor.checks < 5, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.sensor.checks >= 5)
        fixture.overload.stop()
        let checks = fixture.sensor.checks
        try await Task.sleep(for: .milliseconds(200))
        #expect(fixture.sensor.checks == checks)
        fixture.end()
    }

    /// A timer fires late on a busy Mac and never early, so more checks than there was time for mean that several run.
    @Test func thereIsOneTimerHoweverOftenItIsSwitched() async throws {
        let fixture = GuardFixture(interval: 0.02)
        fixture.sensor.now = overloaded
        fixture.sensor.isHeldBack = true
        fixture.start()
        try await fixture.waitForTheHeldBackSample()
        for _ in 0..<5 {
            fixture.overload.set(on: false)
            fixture.overload.set(on: true)
        }
        fixture.sensor.isHeldBack = false
        fixture.sensor.goOn()
        let start = ContinuousClock.now, checks = fixture.sensor.checks
        try await Task.sleep(for: .milliseconds(600))
        let most = (ContinuousClock.now - start) / .milliseconds(20) + 1
        #expect(Double(fixture.sensor.checks - checks) <= most)
        fixture.end()
    }

    @Test func theNotificationNamesThreeAtMost() {
        #expect(OverloadGuard.notification(for: ["node"]).body.contains(": node."))
        #expect(OverloadGuard.notification(for: ["node", "claude", "vite"]).body.contains(": node, claude, vite."))
        let many = OverloadGuard.notification(for: ["node", "claude", "vite", "clang"])
        #expect(many.body.contains(": node, claude, vite…"))
        #expect(!many.title.isEmpty)
    }
}

struct LoadSensorTests {
    @Test func whatGivesWayByItselfIsCountedApart() {
        let keys = (1...4).map { ProcessKey(pid: $0, start: 1) }
        let demands = [keys[0]: ProcessDemand(cpu: 0.5, threads: 2, yields: false),
                       keys[1]: ProcessDemand(cpu: 0.25, threads: 3, yields: false),
                       keys[2]: ProcessDemand(cpu: 0.1, threads: 4, yields: true),
                       ProcessKey(pid: 9, start: 1): ProcessDemand(cpu: 9, threads: 9, yields: false)]
        #expect(OverloadPolicy.Program(program("node", keys.map(member)), demands: demands, use: .awake, lastUse: .now, proxyPorts: [])
                == OverloadPolicy.Program(id: "node", role: .program, cpu: 0.75, wanted: 5, yielding: 4, processes: Set(keys),
                                          use: .awake, lastUse: .now))
    }

    /// Reads the vitals and the processes of this Mac, while the tests keep the display on for a moment.
    @Test func theMacsOwnReadings() async throws {
        let own = try #require(ProcessSampler.key(of: getpid()))
        var assertion = IOPMAssertionID(0)
        let type = kIOPMAssertPreventUserIdleDisplaySleep as CFString, on = IOPMAssertionLevel(kIOPMAssertionLevelOn)
        try #require(IOPMAssertionCreateWithName(type, on, "Toolsy tests" as CFString, &assertion) == kIOReturnSuccess)
        defer { IOPMAssertionRelease(assertion) }
        let sensor = SystemLoadSensor(describe: { readings in
            #expect(!readings.isEmpty)
            return [program("tests", [member(own)])]
        }, lastUse: { _ in .now })
        #expect(sensor.vitals(startingOver: true) == nil)
        #expect(await sensor.sample(startingOver: true) == nil)
        try await Task.sleep(for: .milliseconds(200))
        let vitals = try #require(sensor.vitals(startingOver: false))
        #expect((0...1).contains(vitals.busy))
        #expect(vitals.load > 0)
        let sample = try #require(await sensor.sample(startingOver: false))
        #expect(sample.groups.map(\.id) == ["tests"])
        let tests = try #require(sample.programs.first)
        #expect(tests.id == "tests")
        #expect(tests.lastUse == .now)
        #expect(tests.use.contains(.display))
        #expect(tests.processes == [own])
        #expect(tests.wanted + tests.yielding > 0, "reading the processes was work")
        #expect(sensor.vitals(startingOver: true) == nil, "it starts over whenever it is told to")
        #expect(await sensor.sample(startingOver: true) == nil)
    }
}
