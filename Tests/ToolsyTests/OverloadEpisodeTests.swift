import Foundation
import Testing
@testable import Toolsy

/// A Mac in numbers. It shares its cores fairly among the threads that want one, leaves programs that are slowed down what
/// remains of its efficiency cores, and averages its load over a minute as the kernel does.
nonisolated private struct ToyMac {
    struct Work {
        /// The most threads that want a core at a time.
        var threads: Double
        /// The cores it would use if it always got one at once: as many as threads for work that never waits for anything.
        var cores: Double
    }

    var cores = 10.0
    var efficiencyCores = 6.0
    private(set) var load = 0.0

    /// What each program gets and how many of its threads run or wait on average, on `cores` cores.
    private func share(_ work: [String: Work], _ cores: Double) -> [String: (cpu: Double, wanted: Double)] {
        // The slower everything runs, the more threads wait at a time: down to the speed at which both agree.
        var speed = 1.0
        for _ in 0..<200 {
            let wanted = work.values.reduce(0) { $0 + min($1.threads, $1.cores / speed) }
            let next = wanted > cores ? cores / wanted : 1
            guard abs(next - speed) > 1e-6 else { break }
            speed = next
        }
        return work.mapValues { work in
            let wanted = min(work.threads, work.cores / speed)
            return (wanted * speed, wanted)
        }
    }

    mutating func pass(_ seconds: TimeInterval, _ work: [String: Work],
                       slowed: Set<String>) -> (vitals: OverloadPolicy.Vitals, use: [String: (cpu: Double, wanted: Double)]) {
        let fast = share(work.filter { !slowed.contains($0.key) }, cores)
        let used = fast.values.reduce(0) { $0 + $1.cpu }
        // Even on a full Mac the scheduler lets work in the background have a little.
        let slow = share(work.filter { slowed.contains($0.key) }, max(0.5, min(efficiencyCores, cores - used)))
        let use = fast.merging(slow) { first, _ in first }
        let wanted = use.values.reduce(0) { $0 + $1.wanted }
        load += (wanted - load) * (1 - exp(-seconds / 60))
        return (.init(busy: min(1, use.values.reduce(0) { $0 + $1.cpu } / cores), load: load), use)
    }
}

/// Plays time on the toy Mac with the policy looking every ten seconds.
nonisolated private final class Episode {
    enum Event: Equatable {
        case slowedDown(String), restored(String)
    }

    var mac = ToyMac()
    var policy: OverloadPolicy
    var work: [String: ToyMac.Work]
    var lastUse: [String: AppActivity.LastUse] = [:]
    var uses: [String: PowerAssertions.Use] = [:]
    private(set) var seconds = 0
    private(set) var events: [(at: Int, event: Event)] = []
    private(set) var slowed: [SlowedProgram] = []
    private(set) var samples = 0
    private(set) var notifications = 0
    private(set) var use: [String: (cpu: Double, wanted: Double)] = [:]
    private var isSampling = false

    init(on mac: ToyMac = ToyMac(), _ work: [String: ToyMac.Work]) {
        self.mac = mac
        self.work = work
        policy = OverloadPolicy(cores: Int(mac.cores))
    }

    var now: Date { Date(timeIntervalSinceReferenceDate: TimeInterval(seconds)) }
    var slowedIDs: Set<String> { Set(slowed.map(\.id)) }

    func run(_ minutes: Double) {
        for _ in 0..<Int(minutes * 6) { check() }
    }

    private func check() {
        let slowedBefore = slowedIDs
        let (vitals, use) = mac.pass(10, work, slowed: slowedBefore)
        self.use = use
        seconds += 10
        var programs: [OverloadPolicy.Program]?
        if policy.wantsPrograms(at: vitals) {
            samples += 1
            if isSampling {
                programs = use.map { id, use in
                    var program = OverloadPolicy.Program(id: id, role: lastUse[id] == nil ? .program : .app)
                    if slowedBefore.contains(id) {
                        program.yielding = use.wanted
                    } else {
                        program.cpu = use.cpu
                        program.wanted = use.wanted
                    }
                    program.processes = [ProcessKey(pid: 1, start: UInt64(bitPattern: Int64(id.hashValue)))]
                    program.lastUse = lastUse[id]
                    program.use = uses[id] ?? []
                    return program
                }
            }
            isSampling = true
        } else {
            isSampling = false
        }
        let step = policy.step(.init(time: now, vitals: vitals, programs: programs, slowed: slowed))
        for id in step.restore {
            slowed.removeAll { $0.id == id }
            events.append((seconds, .restored(id)))
        }
        for id in step.slowDown {
            slowed.append(SlowedProgram(id: id, name: id, reason: .overload, since: now))
            events.append((seconds, .slowedDown(id)))
        }
        if !step.slowDown.isEmpty, policy.notifies(at: now) { notifications += 1 }
    }

    func count(_ event: Event) -> Int {
        events.count { $0.event == event }
    }

    /// How much of the speed it would have on an empty Mac a program gets.
    func speed(_ id: String) -> Double {
        guard let use = use[id], use.wanted > 0 else { return 1 }
        return use.cpu / use.wanted
    }
}

nonisolated private let longAgo = AppActivity.LastUse.until(Date(timeIntervalSinceReferenceDate: -7200))

/// Off the main actor, which the other tests need: hours of a Mac take a moment to play.
nonisolated struct OverloadEpisodeTests {
    /// Agents, servers and compilers beside an editor and a browser, as on the day the Mac froze.
    @Test func theMacStaysUsableThroughTheOverloadAndEverythingComesBackAfterwards() throws {
        let episode = Episode(["node": .init(threads: 36, cores: 36), "claude": .init(threads: 18, cores: 12),
                               "editor": .init(threads: 4, cores: 0.6), "browser": .init(threads: 6, cores: 0.8)])
        episode.lastUse = ["editor": .now, "browser": longAgo]
        episode.uses["browser"] = .display
        var unprotected = ToyMac()
        let before = unprotected.pass(10, episode.work, slowed: [])
        let editor = try #require(before.use["editor"])
        #expect(editor.cpu / editor.wanted < 0.2, "without protection a thread gets a fifth of a core at most")

        episode.run(2)
        let first = try #require(episode.events.first)
        #expect(first.event == .slowedDown("node"))
        #expect(first.at <= 60, "the load average needs a while to tell")
        episode.run(30)
        #expect(episode.slowedIDs.isSubset(of: ["node", "claude"]), "neither the editor nor the video")
        #expect(episode.speed("editor") > 0.7)
        #expect(episode.count(.slowedDown("node")) == 1, "it does not go back and forth")
        #expect(episode.notifications == 1)
        #expect(episode.use["node"]!.cpu > 0, "it goes on working")

        // The agents are done.
        episode.work["node"] = .init(threads: 2, cores: 0.2)
        episode.work["claude"] = .init(threads: 2, cores: 0.1)
        episode.run(1)
        #expect(episode.slowed.isEmpty)
        let samples = episode.samples
        episode.run(60)
        #expect(episode.samples == samples, "nothing is sampled while nothing is wrong")
    }

    @Test func anOrdinaryBuildRunsAtFullSpeed() {
        let episode = Episode(["swiftc": .init(threads: 13, cores: 13), "browser": .init(threads: 4, cores: 0.5)])
        episode.run(60)
        #expect(episode.events.isEmpty)
        #expect(episode.samples == 0)
    }

    @Test func openingEverythingAtOnceIsOverBeforeAnythingIsDone() {
        let episode = Episode(["launching": .init(threads: 60, cores: 60)])
        episode.run(0.5)
        episode.work = ["idle": .init(threads: 1, cores: 0.2)]
        episode.run(10)
        #expect(episode.events.isEmpty)
    }

    /// Work that swells and ebbs every minute or two would be slowed down and brought back each time.
    @Test(arguments: [1.0, 1.5, 2, 3])
    func aLoadThatFlapsDoesNotMakeAProgramFlap(_ minutes: Double) {
        let episode = Episode(["tests": .init(threads: 40, cores: 40), "vite": .init(threads: 2, cores: 1)])
        for _ in 0..<Int(60 / minutes) {
            episode.work["tests"] = .init(threads: 40, cores: 40)
            episode.run(minutes)
            episode.work["tests"] = .init(threads: 1, cores: 0.1)
            episode.run(minutes)
        }
        #expect(episode.count(.slowedDown("tests")) <= 7, "in two hours")
        #expect(episode.notifications <= 4)
        #expect(episode.count(.slowedDown("vite")) == 0)
        episode.run(10)
        #expect(episode.slowed.isEmpty)
    }

    /// Bringing one back must not start the next round: with both at full speed there would be an overload again.
    @Test func twoThatDoNotFitTogetherDoNotTakeTurns() {
        let episode = Episode(["a": .init(threads: 14, cores: 14), "b": .init(threads: 12, cores: 12)])
        episode.run(120)
        #expect(episode.slowedIDs == ["a"])
        #expect(episode.events.count == 1)
        episode.work["b"] = .init(threads: 1, cores: 0.5)
        episode.run(2)
        #expect(episode.slowed.isEmpty, "alone it is an ordinary busy program")
        #expect(episode.events.count == 2)
    }

    /// Programs come and go for hours, as agents start and finish their work.
    @Test func throughALongDayTheAppInFrontKeepsItsSpeed() {
        let episode = Episode(["editor": .init(threads: 3, cores: 0.6)])
        episode.lastUse["editor"] = .now
        // The same day every time the test runs.
        var random = UInt64(20_260_811)
        func next(_ limit: Int) -> Int {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(random >> 33) % limit
        }
        var slow = 0, checks = 0
        for _ in 0..<240 {
            let id = "agent\(next(12))"
            episode.work[id] = next(2) == 0 ? nil : .init(threads: Double(1 + next(16)), cores: Double(1 + next(10)))
            episode.run(2)
            checks += 1
            if episode.speed("editor") < 0.4 { slow += 1 }
            #expect(!episode.slowedIDs.contains("editor"))
        }
        #expect(Double(slow) / Double(checks) < 0.05)
        let changes = episode.events.count
        #expect(changes < 240, "in eight hours: \(changes)")
        episode.work = ["editor": .init(threads: 3, cores: 0.6)]
        episode.run(10)
        #expect(episode.slowed.isEmpty)
    }

    /// An Intel Mac has no efficiency cores: what is slowed down yields everywhere, and the rules are the same.
    @Test func aMacWithoutEfficiencyCores() {
        let episode = Episode(on: ToyMac(cores: 8, efficiencyCores: 8),
                              ["node": .init(threads: 30, cores: 30), "editor": .init(threads: 4, cores: 0.6)])
        episode.lastUse["editor"] = .now
        episode.run(10)
        #expect(episode.slowedIDs == ["node"])
        #expect(episode.use["node"]!.cpu > 7, "with nobody else there it gets nearly everything")
        #expect(episode.events.count == 1)
        episode.work["node"] = .init(threads: 10, cores: 10)
        episode.run(2)
        #expect(episode.slowed.isEmpty)
    }

    @Test func aSmallMacIsOverloadedSooner() {
        let work = ["build": ToyMac.Work(threads: 16, cores: 16), "browser": .init(threads: 2, cores: 0.3)]
        let small = Episode(on: ToyMac(cores: 4, efficiencyCores: 4), work)
        let large = Episode(on: ToyMac(cores: 16, efficiencyCores: 4), work)
        small.run(5)
        large.run(5)
        #expect(small.slowedIDs == ["build"])
        #expect(large.events.isEmpty)
    }
}
