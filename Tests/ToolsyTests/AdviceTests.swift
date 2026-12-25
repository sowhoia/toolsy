import AppKit
import Foundation
import Testing
@testable import Toolsy

private let gigabyte = Double(1 << 30)
private let hour: TimeInterval = 60 * 60
private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// The same pid for the same name every time.
private func pid(_ id: String) -> pid_t {
    id.unicodeScalars.reduce(1000) { ($0 * 31 + pid_t($1.value)) % 90_001 }
}

/// An app or program of `memory` gigabytes.
private func group(_ id: String, _ memory: Double = 0.1, cpu: Double = 0, role: ProcessRole = .program,
                   members: [ProcessMember] = []) -> ProcessGroup {
    ProcessGroup(id: id, name: id, icon: nil, memory: UInt64(memory * gigabyte), cpu: cpu, processCount: max(members.count, 1),
                 canQuit: role == .app, applicationPID: role == .app ? pid(id) : nil, role: role, members: members)
}

private func app(_ id: String, _ memory: Double = 0.1, cpu: Double = 0) -> ProcessGroup {
    group(id, memory, cpu: cpu, role: .app)
}

/// A process somebody left behind two hours ago.
private func leftBehind(_ id: String, _ memory: Double, cpu: Double = 0, started: Date? = start - 2 * hour) -> ProcessMember {
    ProcessMember(key: ProcessKey(pid: pid(id), start: 1), executable: "", parent: 1, started: started,
                  memory: UInt64(memory * gigabyte), cpu: cpu, power: nil, isLeftRunning: true)
}

/// A shell that the app `id` has started, and what runs in it, which does the work.
private func started(_ first: pid_t, by id: String) -> [ProcessMember] {
    [(first, pid(id), 0), (first + 1, first, 20)].map { own, parent, cpu in
        ProcessMember(key: ProcessKey(pid: own, start: 1), executable: "", parent: parent, started: nil, memory: nil, cpu: cpu,
                      power: nil)
    }
}

private func slowed(_ id: String, because reason: SlowReason = .user) -> SlowedProgram {
    SlowedProgram(id: id, name: id, reason: reason, since: start)
}

/// The Optimise page on a Mac with 16 GB, where all is well until a test says otherwise.
private struct Page {
    var advisor = Advisor()
    var reading: Advisor.Reading

    init(_ groups: [ProcessGroup] = []) {
        let memory = UInt64(16 * gigabyte)
        reading = Advisor.Reading(
            time: start, groups: groups, cpu: CPULoad(total: 0.3, user: 0.2, system: 0.1, cores: []),
            memory: MemoryReading(used: memory / 2, total: memory, app: 0, wired: 0, compressed: 0, cachedFiles: 0, free: 0,
                                  swapUsed: 0, pressure: .normal),
            storage: StorageReading(volumeName: "", total: 500_000_000_000, available: 200_000_000_000),
            presentSince: start - 10 * hour, assertions: PowerAssertions())
    }

    /// The advice after `count` more samples, at the pace of `ProcessMonitor`.
    mutating func advice(after count: Int = 1) -> [Advice] {
        var advice: [Advice] = []
        for _ in 0..<count {
            reading.time += 2.5
            advice = advisor.advice(on: reading)
        }
        return advice
    }

    /// The ids of the advice after `count` more samples.
    mutating func ids(after count: Int = 1) -> [String] {
        advice(after: count).map(\.id)
    }

    /// Sets how long ago each of the apps was used, in hours.
    mutating func used(_ hours: [String: Double]) {
        for (id, ago) in hours { reading.lastUse[id] = .until(reading.time - ago * hour) }
    }
}

private extension [Advice] {
    var idle: [String] {
        lazy.compactMap { if case .idleApps(let apps) = $0.kind { apps.map(\.id) } else { nil } }.first ?? []
    }
    var leftRunning: [Advice.LeftRunning] {
        lazy.compactMap { if case .leftRunning(let programs) = $0.kind { programs } else { nil } }.first ?? []
    }
    var largest: [String] {
        lazy.compactMap { if case .memoryShort(_, let largest) = $0.kind { largest.map(\.id) } else { nil } }.first ?? []
    }
    var busy: [String: Double] {
        Dictionary(uniqueKeysWithValues: compactMap {
            if case .busyInBackground(let group, let cpu) = $0.kind { (group.id, cpu) } else { nil }
        })
    }
}

struct AdviceTests {
    @Test func aMacThatIsFineGetsNoAdvice() {
        var page = Page([app("Safari", 1.5, cpu: 30), group("node", 0.3, cpu: 60), group("kernel", 2, cpu: 300, role: .otherUser)])
        page.reading.lastUse["Safari"] = .now
        #expect(page.advice(after: 20).isEmpty)
    }

    @Test func nothingIsSaidThatRestsOnAMissingReading() {
        var page = Page([app("Pages", 3), group("node", 3, cpu: 400, members: [leftBehind("a", 3)])])
        page.used(["Pages": 5])
        #expect(page.ids(after: 4) == ["busy:node", "left-running", "idle"])
        page.reading.assertions = nil
        #expect(page.ids(after: 4).isEmpty, "who plays and who is at work is not known")
        page = Page([app("Pages", 3)])
        page.used(["Pages": 5])
        (page.reading.memory, page.reading.cpu, page.reading.storage) = (nil, nil, nil)
        #expect(page.ids(after: 4).isEmpty)
    }

    /// The Mac of the day this was written for: ten cores, a load of 61.
    @Test func theIncident() throws {
        var page = Page([group("node", 9, cpu: 400), group("claude", 6, cpu: 150),
                         app("Editor", 2, cpu: 60), app("Browser", 4, cpu: 80)])
        page.reading.cpu?.total = 1
        page.reading.lastUse = ["Editor": .now, "Browser": .until(start - 300)]
        page.reading.assertions = PowerAssertions(uses: [pid("Browser"): [.display, .audio, .awake]])
        #expect(page.advice(after: 3).isEmpty)
        let advice = page.advice()
        #expect(advice.map(\.id) == ["busy:node", "busy:claude"])
        #expect(advice.busy == ["node": 400, "claude": 150])
        #expect(advice.allSatisfy { $0.severity == .warning }, "the Mac is full")

        page.reading.memory?.pressure = .critical
        #expect(page.ids() == ["memory", "busy:node", "busy:claude"])
        page.reading.slowed = [slowed("node")]
        #expect(page.ids() == ["memory", "busy:claude", "slowed"])
    }

    @Test func theMostPressingComesFirstAndFourAreEnough() {
        var page = Page([app("Pages", 3), group("node", 1, cpu: 400), group("claude", 1, cpu: 150),
                         group("vite", 1, members: [leftBehind("vite", 1)]), group("clang", 0.1)])
        page.used(["Pages": 5])
        page.reading.slowed = [slowed("clang")]
        #expect(page.ids(after: 4) == ["busy:node", "busy:claude", "left-running", "idle"])
        page.reading.storage?.available = 30_000_000_000
        #expect(page.ids() == ["disk", "busy:node", "busy:claude", "left-running"])
        page.reading.memory?.pressure = .warning
        var advice = page.advice()
        #expect(advice.map(\.id) == ["memory", "left-running", "idle", "disk"], "what makes the Mac slow now goes before what may")
        #expect(advice.map(\.severity) == [.warning, .warning, .warning, .notice])
        page.reading.storage?.available = 5_000_000_000
        advice = page.advice()
        #expect(advice.map(\.id) == ["disk", "memory", "left-running", "idle"])
        #expect(advice.first?.severity == .serious)
    }

    /// The page was closed meanwhile, or the clock was set: earlier samples say nothing about now.
    @Test(arguments: [16, 3600, -60] as [TimeInterval])
    func afterAGapItStartsOver(_ gap: TimeInterval) {
        var page = Page([group("node", cpu: 400)])
        #expect(page.ids(after: 4) == ["busy:node"])
        page.reading.time += gap
        #expect(page.ids(after: 3).isEmpty)
        #expect(page.ids() == ["busy:node"])
    }

    @Test func whatTheUserHasSlowedDownIsDealtWith() {
        var page = Page([app("Pages", 3), group("node", 3, cpu: 400, members: [leftBehind("node", 3)])])
        page.used(["Pages": 5])
        page.reading.slowed = [slowed("Pages"), slowed("node")]
        let advice = page.advice(after: 5)
        #expect(advice.map(\.kind) == [.slowedDown([slowed("Pages"), slowed("node")])])
    }

    /// Servers that nobody needs any more are the likely reason for an overload, and stopping them ends it.
    @Test func whatTheProtectionHasSlowedDownMayStillBeLeftRunning() {
        var page = Page([group("node", 3, cpu: 400, members: [leftBehind("node", 3)]), group("claude", 1, cpu: 150)])
        page.reading.slowed = [slowed("node", because: .overload), slowed("claude", because: .overload)]
        #expect(page.ids(after: 5) == ["left-running", "slowed"], "and nothing that is slow already is called busy")
    }

    @Test func theDiskIsNearlyFull() {
        func ids(_ available: Int64, of total: Int64, then later: Int64? = nil) -> [String] {
            var page = Page()
            page.reading.storage = StorageReading(volumeName: "", total: total, available: available)
            let first = page.ids()
            guard let later else { return first }
            page.reading.storage?.available = later
            return page.ids()
        }
        let billion: Int64 = 1_000_000_000
        #expect(ids(50 * billion, of: 500 * billion).isEmpty)
        #expect(ids(50 * billion - 1, of: 500 * billion) == ["disk"], "a tenth")
        #expect(ids(20 * billion, of: 128 * billion).isEmpty)
        #expect(ids(20 * billion - 1, of: 128 * billion) == ["disk"], "a tenth of a small disk would be too little for an update")
        #expect(ids(100 * billion, of: 8000 * billion).isEmpty, "a tenth of a large one is plenty")
        #expect(ids(100 * billion - 1, of: 8000 * billion) == ["disk"])
        #expect(ids(49 * billion, of: 500 * billion, then: 62 * billion) == ["disk"], "a gigabyte more does not make it go")
        #expect(ids(49 * billion, of: 500 * billion, then: 63 * billion).isEmpty)
    }
}

struct IdleAppsAdviceTests {
    @Test func appsNotUsedForTwoHoursAreIdle() {
        var page = Page([app("Pages", 1), app("Numbers", 1.5), app("Mail", 4), app("Xcode", 5)])
        page.used(["Pages": 2, "Mail": 1.99])
        page.reading.lastUse["Numbers"] = .sinceWatching(start - 3 * hour)
        page.reading.lastUse["Xcode"] = .now
        let advice = page.advice()
        #expect(advice.idle == ["Numbers", "Pages"], "the largest first")
        #expect(advice.first?.severity == .notice)
        guard case .idleApps(let apps) = advice.first?.kind else { return }
        #expect(apps.map(\.lastUse) == [.sinceWatching(start - 3 * hour), .until(start - 2 * hour)])
    }

    @Test func onlyWhatHoldsEnoughIsWorthAWord() {
        var page = Page([app("Pages", 0.9), app("Numbers", 0.9), app("Notes", 0.24)])
        page.used(["Pages": 5, "Numbers": 5, "Notes": 5])
        #expect(page.advice().isEmpty, "a tenth of the memory")
        page.reading.groups.append(app("Keynote", 0.25))
        page.used(["Keynote": 5])
        #expect(page.advice().idle == ["Numbers", "Pages", "Keynote"], "an eighth, and Notes would free next to nothing")
        page = Page([app("Pages", 0.9), app("Numbers", 0.9), app("Notes", 0.24)])
        page.used(["Pages": 5, "Numbers": 5, "Notes": 5])
        page.reading.memory?.total = UInt64(8 * gigabyte)
        #expect(page.advice().idle == ["Numbers", "Pages", "Notes"], "on a Mac with 8 GB it is a quarter")
    }

    @Test func whenMemoryIsShortLessWillDo() {
        var page = Page([app("Pages", 0.4), app("Notes", 0.13), app("Mail", 1), app("Clock", 0.1)])
        page.used(["Pages": 0.6, "Notes": 0.5, "Mail": 0.4, "Clock": 3])
        #expect(page.advice().isEmpty)
        page.reading.memory?.pressure = .warning
        let advice = page.advice()
        #expect(advice.map(\.id) == ["memory", "idle"])
        #expect(advice.idle == ["Pages", "Notes"])
        #expect(advice.allSatisfy { $0.severity == .warning })
        // Quitting one of them ends the pressure: the others are no less idle.
        page.reading.memory?.pressure = .normal
        page.reading.groups.removeFirst()
        #expect(page.advice(after: 20).idle == ["Notes"])
    }

    @Test func anAppAtWorkIsNotIdle() {
        for (what, change) in [
            ("plays", { $0.reading.assertions = PowerAssertions(uses: [pid("Pages"): .audio]) }),
            ("shows a film", { $0.reading.assertions = PowerAssertions(uses: [pid("Pages"): .display]) }),
            ("downloads", { $0.reading.assertions = PowerAssertions(uses: [pid("Pages"): .awake]) }),
            ("works", { $0.reading.groups[0].cpu = 20 }),
            ("its terminal works", { $0.reading.groups.append(group("node", cpu: 20, members: started(100, by: "Pages"))) }),
            ("what it started downloads", {
                $0.reading.groups.append(group("curl", members: started(100, by: "Pages")))
                $0.reading.assertions = PowerAssertions(uses: [101: .awake])
            }),
            ("carries the connections of others", { $0.reading.carriesConnections = { $0.id == "Pages" } }),
            ("cannot be quit", { $0.reading.groups[0].canQuit = false }),
            ("is a part of macOS", { $0.reading.groups[0].role = .system }),
            ("nobody knows its use", { $0.reading.lastUse = [:] }),
            ("nobody was there", { $0.reading.presentSince = nil }),
            // An app left in the evening has not been idle for a night of the user's.
            ("the user has just come back", { $0.reading.presentSince = start - 1.5 * hour }),
        ] as [(String, (inout Page) -> Void)] {
            var pages = app("Pages", 3)
            pages.members = [ProcessMember(key: ProcessKey(pid: pid("Pages"), start: 1), executable: "", parent: 1, started: nil,
                                           memory: nil, cpu: 0, power: nil)]
            var page = Page([pages])
            page.used(["Pages": 10])
            var changed = page
            #expect(page.advice().idle == ["Pages"])
            change(&changed)
            #expect(changed.advice().isEmpty, "\(what)")
        }
    }

    /// The user reads the list and may be going through it.
    @Test func whatWasNamedStaysUntilItIsUsedOrGone() {
        var page = Page([app("Pages", 1.2), app("Numbers", 1.1), app("Keynote", 0.26)])
        page.used(["Pages": 5, "Numbers": 5, "Keynote": 5])
        #expect(page.advice().idle == ["Pages", "Numbers", "Keynote"])
        page.reading.groups[1].memory = UInt64(1.22 * gigabyte)
        #expect(page.advice().idle == ["Pages", "Numbers", "Keynote"], "no row changes places for a few megabytes")
        page.reading.groups[2].memory = UInt64(0.2 * gigabyte)
        page.reading.groups[2].cpu = 60
        #expect(page.advice(after: 3).idle.contains("Keynote"))
        #expect(page.advice().idle == ["Pages", "Numbers"], "it has been at work for ten seconds")
        page.reading.lastUse["Pages"] = .now
        #expect(page.advice().idle == ["Numbers"])
        page.reading.groups.remove(at: 1)
        #expect(page.advice().isEmpty)
    }

    /// An app without a Dock icon is used through the menu bar and never in front: a password manager, a VPN. `canQuit` keeps
    /// them out.
    @Test func onlyAppsWithADockIconCanBeCalledIdle() {
        let others = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .regular }
        #expect(others.allSatisfy { !ProcessMonitor.canQuit($0) })
    }
}

struct BusyProgramsAdviceTests {
    @Test func aCoreForTenSecondsIsBusy() {
        var page = Page([group("node", cpu: 100)])
        #expect(page.ids(after: 3).isEmpty)
        page.reading.groups[0].cpu = 200
        let advice = page.advice()
        #expect(advice.busy == ["node": 125])
        #expect(advice.first?.severity == .notice)
        page.reading.groups[0].cpu = 0
        #expect(page.ids(after: 3) == ["busy:node"], "a pause is not the end")
        #expect(page.ids().isEmpty)
        page.reading.groups[0].cpu = 400
        #expect(page.ids(after: 3).isEmpty)
        page.reading.groups[0].cpu = 99
        #expect(page.ids().isEmpty)
        page.reading.groups[0].cpu = 400
        #expect(page.ids(after: 3).isEmpty, "a spike now and then is not work")
    }

    @Test func onlyWhatTheUserMayNotKnowOfAndCouldSlowDown() {
        for (what, isNamed, change) in [
            ("in front", false, { $0.reading.lastUse["node"] = .now }),
            ("plays", false, { $0.reading.assertions = PowerAssertions(uses: [pid("node"): .audio]) }),
            ("shows a film", false, { $0.reading.assertions = PowerAssertions(uses: [pid("node"): [.display, .awake]]) }),
            ("only keeps the Mac awake", true, { $0.reading.assertions = PowerAssertions(uses: [pid("node"): .awake]) }),
            ("a part of macOS", false, { $0.reading.groups[0].role = .system }),
            ("of another user", false, { $0.reading.groups[0].role = .otherUser }),
            ("a mod", false, { $0.reading.groups[0].role = .toolsy }),
            ("never to be slowed down", false, { $0.reading.neverSlowDown = ["node"] }),
        ] as [(String, Bool, (inout Page) -> Void)] {
            var page = Page([app("node", cpu: 400)])
            change(&page)
            #expect(page.ids(after: 5) == (isNamed ? ["busy:node"] : []), "\(what)")
        }
    }

    @Test func whatAnAppDidInFrontIsNoBackgroundWork() {
        var page = Page([app("Xcode", cpu: 600)])
        page.reading.lastUse["Xcode"] = .now
        #expect(page.ids(after: 10).isEmpty)
        page.used(["Xcode": 0])
        #expect(page.ids(after: 3).isEmpty)
        #expect(page.ids() == ["busy:Xcode"])
    }

    @Test func theTwoBusiestKeepTheirPlaces() {
        var page = Page([group("vite", cpu: 150), group("node", cpu: 400), group("clang", cpu: 200)])
        #expect(page.ids(after: 4) == ["busy:node", "busy:clang"])
        page.reading.groups = [group("vite", cpu: 900), group("node", cpu: 110), group("clang", cpu: 300)]
        #expect(page.ids(after: 8) == ["busy:node", "busy:clang"], "nothing jumps while the user reads")
        page.reading.groups.remove(at: 1)
        #expect(page.ids() == ["busy:clang", "busy:vite"])
    }

    @Test func itIsMorePressingWhereOthersWaitOrTheMacIsHot() {
        var page = Page([group("node", cpu: 400)])
        #expect(page.advice(after: 4).first?.severity == .notice)
        page.reading.thermalState = .serious
        #expect(page.advice().first?.severity == .warning)
        page.reading.thermalState = .fair
        page.reading.cpu?.total = 0.95
        #expect(page.advice(after: 3).first?.severity == .notice)
        #expect(page.advice().first?.severity == .warning)
        page.reading.cpu?.total = 0.8
        #expect(page.advice(after: 3).first?.severity == .warning)
        #expect(page.advice().first?.severity == .notice)
    }
}

struct LeftRunningAdviceTests {
    @Test func whatNobodyNeedsAnyMoreIsNamedWithItsOwnNumbers() throws {
        var kept = leftBehind("kept", 5, cpu: 5)
        kept.isLeftRunning = false
        var page = Page([group("node", 5.7, cpu: 8, members: [kept, leftBehind("a", 0.3, cpu: 1), leftBehind("b", 0.4, cpu: 2)]),
                         group("vite", 0.1, members: [leftBehind("c", 0.1)])])
        let advice = page.advice(), programs = advice.leftRunning
        #expect(advice.map(\.id) == ["left-running"])
        #expect(advice.first?.severity == .notice)
        #expect(programs.map(\.id) == ["node", "vite"])
        let node = try #require(programs.first)
        #expect(node.members.map(\.key.pid) == [pid("a"), pid("b")])
        #expect(node.cpu == 3)
        #expect(abs(Double(node.memory) / gigabyte - 0.7) < 0.001)
        page.reading.memory?.pressure = .warning
        #expect(page.advice().first { $0.id == "left-running" }?.severity == .warning)
    }

    @Test func littleMemoryAndNoWorkIsNotWorthAWord() {
        var page = Page([group("node", members: [leftBehind("a", 0.25), leftBehind("b", 0.24)])])
        #expect(page.advice(after: 10).isEmpty)
        page.reading.groups[0].members[1] = leftBehind("b", 0.25)
        #expect(page.ids() == ["left-running"], "half a gigabyte of sixteen")
        page = Page([group("node", members: [leftBehind("a", 0.01, cpu: 30), leftBehind("b", 0.01, cpu: 19)])])
        #expect(page.advice(after: 10).isEmpty)
        page.reading.groups[0].members[1].cpu = 20
        #expect(page.ids(after: 3).isEmpty)
        #expect(page.ids() == ["left-running"], "half a core for nothing")
    }

    @Test func whatMayBeMeantToRunIsNotNamed() {
        for (what, change) in [
            ("started a moment ago", { $0.members[0].started = start - 0.49 * hour }),
            ("started nobody knows when", { $0.members[0].started = nil }),
            ("not left behind", { $0.members[0].isLeftRunning = false }),
            ("a part of macOS", { $0.role = .system }),
            ("a mod", { $0.role = .toolsy }),
        ] as [(String, (inout ProcessGroup) -> Void)] {
            var page = Page([group("mpv", members: [leftBehind("mpv", 3, cpu: 90)])])
            change(&page.reading.groups[0])
            #expect(page.advice(after: 5).isEmpty, "\(what)")
        }
        var page = Page([group("mpv", members: [leftBehind("mpv", 3, cpu: 90)])])
        page.reading.assertions = PowerAssertions(uses: [pid("mpv"): .audio])
        #expect(page.advice(after: 5).isEmpty, "the user hears it")
        page.reading.assertions = PowerAssertions()
        #expect(page.ids() == ["left-running"])
    }

    @Test func itStaysUntilTheLastIsStopped() {
        var page = Page([group("node", members: [leftBehind("a", 0.5), leftBehind("b", 0.1)])])
        #expect(page.advice().leftRunning.first?.members.count == 2)
        page.reading.groups[0].members.removeFirst()
        #expect(page.advice(after: 10).leftRunning.first?.members.count == 1)
        page.reading.groups[0].members = []
        #expect(page.advice().isEmpty)
    }

    /// Stopping what nobody needs is better than slowing it down, but the rest of the program may be busy enough by itself.
    @Test func aBusyProgramLeftRunningIsNamedOnce() {
        var page = Page([group("node", cpu: 300, members: [leftBehind("a", 1, cpu: 300)])])
        #expect(page.ids(after: 10) == ["left-running"])
        // Its share goes up and down, and so must not what is said.
        for sample in 0..<12 {
            let wasted = sample.isMultiple(of: 2) ? 300.0 : 0
            page.reading.groups = [group("node", cpu: 90 + wasted, members: [leftBehind("a", 1, cpu: wasted)])]
            #expect(page.ids() == ["left-running"])
        }
        for sample in 0..<12 {
            let wasted = sample.isMultiple(of: 2) ? 300.0 : 0
            page.reading.groups = [group("node", cpu: 120 + wasted, members: [leftBehind("a", 1, cpu: wasted)])]
            let advice = page.advice()
            #expect(advice.busy == (sample < 3 ? [:] : ["node": 120]))
            #expect(!advice.leftRunning.isEmpty)
        }
    }

    @Test func anIdleAppLeftRunningIsNamedOnce() {
        var page = Page([group("Pages", 3, role: .app, members: [leftBehind("Pages", 3)]), app("Mail", 3)])
        page.used(["Pages": 5, "Mail": 5])
        let advice = page.advice()
        #expect(advice.leftRunning.map(\.id) == ["Pages"])
        #expect(advice.idle == ["Mail"])
    }
}

struct MemoryAdviceTests {
    private let groups = [app("Browser", 5), app("Xcode", 4), group("node", 3), app("Mail", 2), group("mds", 6, role: .system)]

    @Test func pressureIsNamedWithWhatHoldsTheMost() {
        var page = Page(groups)
        #expect(page.advice().isEmpty)
        page.reading.memory?.pressure = .warning
        var advice = page.advice()
        #expect(advice.map(\.id) == ["memory"])
        #expect(advice.first?.severity == .warning)
        #expect(advice.largest == ["Browser", "Xcode", "node"], "nothing can be done about macOS")
        page.reading.memory?.pressure = .critical
        #expect(page.advice().first?.severity == .serious)
        // The last place does not go back and forth between two that are a few megabytes apart.
        page.reading.groups[3].memory = UInt64(3.1 * gigabyte)
        #expect(page.advice().largest == ["Browser", "Xcode", "node"])
        page.reading.groups[3].memory = UInt64(3.5 * gigabyte)
        advice = page.advice()
        #expect(advice.largest == ["Browser", "Xcode", "Mail"])
    }

    @Test func itCountsUntilThePressureHasBeenNormalForAWhile() {
        var page = Page(groups)
        page.reading.memory?.pressure = .warning
        #expect(page.ids() == ["memory"])
        page.reading.memory?.pressure = .normal
        #expect(page.ids(after: 11) == ["memory"])
        #expect(page.ids().isEmpty)
    }

    /// Free Up Memory holds the pressure up for a few seconds, and the reading of it can be a moment old.
    @Test func toolsysOwnReclaimIsNoPressure() {
        var page = Page(groups)
        page.reading.memory?.pressure = .critical
        page.reading.isReclaimingMemory = true
        #expect(page.advice(after: 3).isEmpty)
        page.reading.isReclaimingMemory = false
        #expect(page.advice().isEmpty)
        #expect(page.advice().first?.severity == .serious, "by now it is the apps’")

        page = Page(groups)
        page.reading.memory?.swapUsed = UInt64(5 * gigabyte)
        page.reading.memory?.pressure = .critical
        page.reading.isReclaimingMemory = true
        #expect(page.advice().first?.severity == .notice, "much swap is worth a word, and nothing is wrong beyond that")
    }

    @Test func muchSwapMeansThatAppsWantMoreThanThereIs() {
        var page = Page(groups)
        page.reading.memory?.swapUsed = UInt64(3.9 * gigabyte)
        #expect(page.advice().isEmpty)
        page.reading.memory?.swapUsed = UInt64(4 * gigabyte)
        #expect(page.advice().first?.severity == .notice)
        page.reading.memory?.swapUsed = UInt64(3.3 * gigabyte)
        #expect(page.ids() == ["memory"])
        page.reading.memory?.swapUsed = UInt64(3.1 * gigabyte)
        #expect(page.advice().isEmpty)
    }

    @Test func whatAnotherSuggestionNamesIsNotListedAgain() {
        var page = Page(groups + [group("vite", 4.5, members: [leftBehind("vite", 4.5)])])
        page.used(["Xcode": 3])
        page.reading.memory?.pressure = .warning
        let advice = page.advice()
        #expect(advice.map(\.id) == ["memory", "left-running", "idle"])
        #expect(advice.largest == ["Browser", "node", "Mail"])
    }

    /// Of more than four suggestions the last is not shown, and what it alone names must not be missing above.
    @Test func whatASuggestionNamesThatIsNotShownIsListed() {
        var page = Page(groups + [group("a", cpu: 200), group("b", cpu: 200)])
        page.used(["Xcode": 3])
        page.reading.memory?.pressure = .critical
        page.reading.cpu?.total = 0.95
        page.reading.storage = StorageReading(volumeName: "", total: 500_000_000_000, available: 1_000_000_000)
        let advice = page.advice(after: 4)
        #expect(advice.map(\.id) == ["disk", "memory", "busy:a", "busy:b"])
        #expect(advice.largest.contains("Xcode"))
    }
}

struct AdviceReadingTests {
    /// Only reads: what the programs assert, and how hot the Mac is.
    @Test func aReadingTakesWhatThePageHas() throws {
        let activity = AppActivity(center: NotificationCenter(), frontmost: { 7 }, key: { ProcessKey(pid: $0, start: 1) },
                                   isDisplayAwake: { true }, isSessionInFront: { true }, now: { start })
        activity.start()
        var front = app("Pages")
        front.applicationPID = 7
        let reading = Advisor.Reading(groups: [front, app("Mail"), group("node")], cpu: nil, memory: nil, isReclaimingMemory: true,
                                      storage: nil, activity: activity, slowed: [slowed("node")], neverSlowDown: ["vite"])
        #expect(reading.lastUse["Pages"] == .now)
        #expect(reading.lastUse["Mail"] == .sinceWatching(start))
        #expect(reading.lastUse["node"] == nil)
        #expect(reading.presentSince == start)
        #expect(reading.assertions != nil)
        #expect(reading.isReclaimingMemory && reading.slowed == [slowed("node")] && reading.neverSlowDown == ["vite"])
        #expect(abs(reading.time.timeIntervalSinceNow) < 10)
    }
}
