import Darwin
import Foundation
import Testing
@testable import Toolsy

struct ProcessDemandTests {
    private typealias Counters = DemandSampler.Counters

    @Test func demandIsWhatWasUsedAndWaitedForSinceTheSampleBefore() throws {
        let before = Counters(time: 1000, cpu: 500, runnable: 700), now = Counters(time: 2000, cpu: 700, runnable: 3700)
        let demand = try #require(DemandSampler.demand(from: before, to: now, startedAt: 10, previousSample: 990))
        #expect(demand == (0.2, 3), "three threads wanted a core all the time and shared a fifth of one")
    }

    /// A compiler that lives for a second of the ten between two samples wants a whole core while it is there, and the next
    /// one follows it.
    @Test func aProcessThatStartedMeanwhileIsAveragedOverItsOwnAge() throws {
        let now = Counters(time: 2000, cpu: 40, runnable: 100)
        let demand = try #require(DemandSampler.demand(from: nil, to: now, startedAt: 1900, previousSample: 1000))
        #expect(demand == (0.4, 1))
    }

    @Test func aProcessThatWasMissedBeforeCannotBeToldYet() {
        let now = Counters(time: 2000, cpu: 900, runnable: 900)
        #expect(DemandSampler.demand(from: nil, to: now, startedAt: 10, previousSample: 1000) == nil)
        #expect(DemandSampler.demand(from: now, to: now, startedAt: 10, previousSample: 1000) == nil, "no time has passed")
    }

    @Test func aRunningThreadIsOneThatWantsACore() throws {
        // The counters are read a moment apart, and a thread that ends takes its time along.
        let start = Counters(time: 0, cpu: 0, runnable: 0), behind = Counters(time: 1000, cpu: 900, runnable: 880)
        #expect(try #require(DemandSampler.demand(from: start, to: behind, startedAt: 0, previousSample: 0)) == (0.9, 0.9))
        let before = Counters(time: 0, cpu: 500, runnable: 500), fallen = Counters(time: 1000, cpu: 100, runnable: 100)
        #expect(try #require(DemandSampler.demand(from: before, to: fallen, startedAt: 0, previousSample: 0)) == (0, 0))
    }

    /// One child of the test's own that never waits for anything, for half a second at normal priority and as long in the
    /// background state.
    @Test func aBusyChildWantsOneCoreAndYieldsInTheBackground() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/yes")
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        let pid = child.processIdentifier
        // Not waited for: that would hold up the tests that run beside this one, and Foundation reaps it.
        defer { kill(pid, SIGKILL) }
        let key = try #require(ProcessSampler.key(of: pid))
        let sampler = DemandSampler()
        #expect(await sampler.sample() == nil, "the first sample has nothing to compare with")
        try await Task.sleep(for: .milliseconds(500))
        let sample = try #require(await sampler.sample())
        // Nobody uses a virtual machine such as a runner of the CI, so nothing there has to be busy but this test.
        #expect(isVirtualMachine || sample.values.contains { $0.threads > 0 && !$0.yields }, "the user’s apps run at normal priority")
        let normal = try #require(sample[key])
        // On a Mac busy with other work it waits for much of the time. That counts like running.
        #expect((0.5...1.5).contains(normal.threads), "\(normal)")
        #expect(normal.cpu <= normal.threads)
        let own = try #require(ProcessSampler.key(of: getpid()).flatMap { sample[$0] })
        #expect(normal.yields == own.yields, "the child inherits the priority of the tests")

        #expect(setpriority(PRIO_DARWIN_PROCESS, id_t(pid), PRIO_DARWIN_BG) == 0)
        try await Task.sleep(for: .milliseconds(500))
        var background = try #require(await sampler.sample()?[key])
        // The kernel counts a wait when it is over, and on a busy Mac one in the background state can last for seconds.
        for _ in 0..<20 where background.threads <= 0.5 {
            try await Task.sleep(for: .milliseconds(500))
            background = try #require(await sampler.sample()?[key])
        }
        #expect(background.threads > 0.5, "\(background)")
        #expect(background.yields)
        #expect(await sampler.sample(startingOver: true) == nil)
    }
}
