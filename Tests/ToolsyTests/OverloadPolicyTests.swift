import Foundation
import Testing
@testable import Toolsy

private typealias Policy = OverloadPolicy
private typealias Program = OverloadPolicy.Program

private let overloaded = Policy.Vitals(busy: 1, load: 61)
private let calm = Policy.Vitals(busy: 0.3, load: 3)

/// The policy at a Mac with ten cores, a check every ten seconds, and a control that does what the policy says. A program is
/// told as it is at full speed; while it is slowed down, its processes give way.
private struct Checks {
    var policy = Policy(cores: 10)
    var time = Date(timeIntervalSinceReferenceDate: 0)
    var slowed: [SlowedProgram] = []
    var neverSlowDown: Set<String> = []

    @discardableResult
    mutating func check(_ vitals: Policy.Vitals, _ programs: [Program]?) -> Policy.Step {
        time += 10
        let programs = programs?.map { program in
            var program = program
            if slowed.contains(where: { $0.id == program.id }) {
                program.yielding += program.wanted
                program.cpu = 0
                program.wanted = 0
            }
            return program
        }
        return check(vitals, asTheyAre: programs)
    }

    @discardableResult
    mutating func check(_ vitals: Policy.Vitals, asTheyAre programs: [Program]?) -> Policy.Step {
        let step = policy.step(Policy.Reading(time: time, vitals: vitals, programs: programs, slowed: slowed,
                                              neverSlowDown: neverSlowDown))
        slowed.removeAll { step.restore.contains($0.id) }
        slowed += step.slowDown.map { SlowedProgram(id: $0, name: $0, reason: .overload, since: time) }
        return step
    }

    /// As many checks in a row, and everything slowed down in them.
    mutating func slowedDown(in count: Int, _ programs: [Program]) -> [String] {
        (0..<count).flatMap { _ in check(overloaded, programs).slowDown }
    }

    /// How long it takes from now on until something is brought back, looking for an hour at most.
    mutating func secondsUntilRestored(_ vitals: Policy.Vitals, _ programs: [Program]) -> TimeInterval? {
        let start = time
        for _ in 0..<360 where !check(vitals, programs).restore.isEmpty { return time.timeIntervalSince(start) }
        return nil
    }
}

private func key(_ pid: pid_t) -> ProcessKey {
    ProcessKey(pid: pid, start: UInt64(pid))
}

/// A program that wants `wanted` cores and, unless told otherwise, gets as much of them as everybody does.
private func program(_ id: String, _ wanted: Double, cpu: Double? = nil, _ change: (inout Program) -> Void = { _ in }) -> Program {
    var program = Program(id: id, cpu: cpu ?? wanted * 0.15, wanted: wanted, processes: [key(pid_t(id.hashValue & 0xffff))])
    change(&program)
    return program
}

private func app(_ id: String, _ wanted: Double, cpu: Double? = nil, lastUse: AppActivity.LastUse) -> Program {
    program(id, wanted, cpu: cpu) {
        $0.role = .app
        $0.lastUse = lastUse
    }
}

struct OverloadNoticeTests {
    @Test func anOverloadIsAFullMacWithTwiceTheWorkItCanDo() {
        let policy = Policy(cores: 10)
        #expect(policy.isOverloaded(.init(busy: 0.9, load: 20)))
        #expect(!policy.isOverloaded(.init(busy: 1, load: 19.9)))
        #expect(!policy.isOverloaded(.init(busy: 0.89, load: 61)), "the load average still tells of a minute ago")
        #expect(Policy(cores: 4).isOverloaded(.init(busy: 1, load: 8)))
    }

    @Test func aBuildThatKeepsEveryCoreBusyIsNoOverloadAndNothingIsSampled() {
        var checks = Checks()
        for load in [9.0, 12, 13, 15, 19] {
            #expect(!checks.policy.wantsPrograms(at: .init(busy: 1, load: load)))
            #expect(checks.check(.init(busy: 1, load: load), nil) == Policy.Step())
        }
    }

    @Test func oneOverloadedCheckIsNotEnough() {
        var checks = Checks()
        let programs = [program("node", 40)]
        for _ in 0..<5 {
            #expect(checks.policy.wantsPrograms(at: overloaded), "the next check needs something to compare with")
            #expect(checks.check(overloaded, programs) == Policy.Step())
            #expect(checks.check(calm, nil) == Policy.Step())
        }
        #expect(checks.slowedDown(in: 2, programs) == ["node"])
    }

    /// A build under `nice`, Spotlight, what macOS or the user has put in the background: it makes a load, and nobody waits for it.
    @Test func workThatGivesWayByItselfIsNoReasonToSlowDownAnything() {
        var checks = Checks()
        let build = program("clang", 0) { $0.yielding = 45 }
        #expect(checks.slowedDown(in: 6, [build, program("vite", 6), program("claude", 5)]).isEmpty)
    }

    @Test func whatRootDoesIsNoReasonEither() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 6, [program("node", 12), program("vite", 7.9)]).isEmpty)
        #expect(checks.slowedDown(in: 1, [program("node", 12), program("vite", 8)]) == ["node"])
    }
}

struct OverloadChoiceTests {
    /// The numbers of the day a Mac with ten cores froze until macOS ended the session: load 61, `node` ×36 at 400 % in total,
    /// `claude` ×18 at 150 %, an editor in front at 60 % and a browser playing a video at 80 %.
    @Test func theDayTheMacFroze() {
        var checks = Checks()
        let node = program("node", 36, cpu: 4), claude = program("claude", 16, cpu: 1.5)
        let editor = app("editor", 3, cpu: 0.6, lastUse: .now)
        var browser = app("browser", 3, cpu: 0.8, lastUse: .until(Date(timeIntervalSinceReferenceDate: -3600)))
        browser.use = [.display, .audio]
        let others = (0..<5).map { program("tool\($0)", 0.6, cpu: 0.1) }

        #expect(checks.check(overloaded, nil) == Policy.Step(), "the first sample has nothing to compare with")
        #expect(checks.check(overloaded, [node, claude, editor, browser] + others) == Policy.Step(slowDown: ["node"]))
        // Without node the others get more of the cores; claude still wants more than there is room for.
        let relieved = [node, program("claude", 16, cpu: 6), app("editor", 1.5, cpu: 1.1, lastUse: .now), browser] + others
        #expect(checks.check(overloaded, relieved) == Policy.Step(), "first see what it has done")
        #expect(checks.check(overloaded, relieved) == Policy.Step(slowDown: ["claude"]))
        for _ in 0..<30 {
            #expect(checks.check(overloaded, relieved) == Policy.Step(), "the editor in front and the video are never touched")
        }
        #expect(checks.policy.easingSince == Date(timeIntervalSinceReferenceDate: 20))
    }

    @Test func theHeaviestFirstAndNoMoreThanItTakes() {
        var checks = Checks()
        // Without the first, 13 cores of work are left for ten: an ordinary busy Mac.
        #expect(checks.slowedDown(in: 10, [program("c", 3), program("a", 12), program("b", 10)]) == ["a"])
        // Half of the work goes at once, the rest after another look.
        checks = Checks()
        let programs = [program("c", 20), program("a", 40), program("b", 30)]
        #expect(checks.slowedDown(in: 2, programs) == ["a", "b"])
        #expect(checks.slowedDown(in: 1, programs) == [])
        #expect(checks.slowedDown(in: 1, programs) == ["c"])
    }

    /// With what makes the overload out of bounds, slowing down a tenth of the work helps nobody.
    @Test func nothingIsSlowedDownWhereItWouldNotHelp() {
        var checks = Checks()
        checks.neverSlowDown = ["node"]
        #expect(checks.slowedDown(in: 10, [program("node", 40), program("vite", 9)]).isEmpty)
        #expect(checks.slowedDown(in: 1, [program("node", 40), program("vite", 10)]) == ["vite"], "a fifth of the work")
        checks = Checks()
        checks.neverSlowDown = ["node"]
        #expect(checks.slowedDown(in: 2, [program("node", 40), program("vite", 7), program("clang", 6)]) == ["vite", "clang"],
                "it is what they make together that counts")
    }

    @Test func manySmallProgramsAreLeftAlone() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 10, (0..<40).map { program("tool\($0)", 0.9) }).isEmpty, "none of them makes a difference")
        checks = Checks()
        let tools = (0..<5).map { program("tool\($0)", 3) }
        #expect(checks.slowedDown(in: 2, [program("node", 30), program("vite", 3)] + tools) == ["node"])
        #expect(checks.slowedDown(in: 10, [program("vite", 1.9)] + (0..<18).map { program("tool\($0)", 1.1) }).isEmpty)
        // A tenth of the work is less than a core on a small Mac.
        checks = Checks()
        checks.policy = Policy(cores: 4)
        checks.neverSlowDown = ["node"]
        #expect(checks.slowedDown(in: 10, [program("node", 6.4), program("vite", 0.9), program("clang", 0.9)]).isEmpty)
    }

    /// Read on an overloaded Mac (load 124): the browser's threads of low priority wait for a turn that does not come. They hold
    /// nobody up, and going by the wait alone would slow down the wrong program.
    @Test func threadsThatHardlyRunDoNotMakeAProgramHeavy() throws {
        let programs = [program("node", 22.7, cpu: 1.76), program("python", 14.4, cpu: 1.07), program("clang", 7.8, cpu: 0.61),
                        program("claude", 8.1, cpu: 0.33), program("browser", 12.2, cpu: 0.24), program("helper", 3.9, cpu: 0.53)]
        let weights = Policy.weights(of: programs)
        #expect(weights["node"] == 22.7)
        #expect(weights["clang"] == 7.8)
        #expect(try #require(weights["browser"]) < 4)
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, programs) == ["node", "python"])
    }

    /// Everything the user would notice at once, and what is not the user's, is out of bounds, even as the only heavy program.
    @Test func whatTheUserWouldNoticeIsNotSlowedDown() {
        let start = Checks().time
        let changes: [(what: String, change: (inout Program) -> Void)] = [
            ("in front", { $0.lastUse = .now }),
            ("in front four minutes ago", { $0.lastUse = .until(start - 200) }),
            ("just launched", { $0.lastUse = .sinceLaunch(start - 120) }),
            ("perhaps in front before Toolsy started", { $0.lastUse = .sinceWatching(start - 120) }),
            ("playing", { $0.use = [.audio, .awake] }),
            ("keeping the display on", { $0.use = .display }),
            ("carrying connections", { $0.carriesConnections = true }),
            ("a part of macOS", { $0.role = .system }),
            ("another user's", { $0.role = .otherUser }),
            ("a mod's", { $0.role = .toolsy }),
        ]
        for (what, change) in changes {
            var checks = Checks()
            #expect(checks.slowedDown(in: 6, [program("heavy", 40, change), program("vite", 12)]) == ["vite"], "\(what)")
        }
    }

    @Test func theRestIsFairGame() {
        let start = Checks().time
        let changes: [(what: String, change: (inout Program) -> Void)] = [
            ("in the background for long", { $0.lastUse = .until(start - 600) }),
            ("never in front since Toolsy started", { $0.lastUse = .sinceWatching(start - 600) }),
            ("only keeping the Mac awake", { $0.use = .awake }),
        ]
        for (what, change) in changes {
            var checks = Checks()
            #expect(checks.slowedDown(in: 2, [program("heavy", 40, change), program("vite", 12)]) == ["heavy"], "\(what)")
        }
    }

    @Test func theUsersListIsRespected() {
        var checks = Checks()
        checks.neverSlowDown = ["node"]
        #expect(checks.slowedDown(in: 6, [program("node", 40), program("vite", 10)]) == ["vite"])
    }

    @Test func aProgramThatCannotBeSlowedDownMakesWayForTheNext() {
        var checks = Checks()
        let programs = [program("node", 40), program("vite", 10)]
        #expect(checks.slowedDown(in: 2, programs) == ["node"])
        checks.slowed = []
        checks.policy.noteRefusal(of: "node")
        #expect(checks.policy.easingSince == nil)
        #expect(checks.slowedDown(in: 1, programs) == ["vite"], "the next check looks for another one")
        #expect(checks.slowedDown(in: 10, programs).isEmpty, "it is not tried over and over")
        var later = checks
        for _ in 0..<70 { later.check(calm, [program("node", 1), program("vite", 0.1)]) }
        #expect(later.slowedDown(in: 2, programs) == ["node"], "but again once the Mac has been calm for ten minutes")
        // Its processes were gone before anything could be done: the new ones are another matter.
        #expect(checks.slowedDown(in: 2, [program("node", 40) { $0.processes = [key(70_000)] }, programs[1]]) == ["node"])
    }
}

struct OverloadUndoTests {
    /// node and vite slowed down, on a Mac where other programs want `others` cores.
    private func easing(_ programs: [Program]) -> Checks {
        var checks = Checks()
        let slowed = checks.slowedDown(in: 4, programs)
        #expect(Set(slowed) == Set(programs.map(\.id)))
        return checks
    }

    @Test func aProgramThatHasCalmedDownComesBackAfterHalfAMinute() {
        var checks = easing([program("node", 40)])
        #expect(checks.secondsUntilRestored(overloaded, [program("node", 0.6), program("vite", 14.9)]) == nil,
                "still at work, and there is no room for it")
        #expect(checks.secondsUntilRestored(overloaded, [program("node", 0.4), program("vite", 14.9)]) == 40,
                "calm at the first of these checks, and for 30 s since")
        #expect(checks.policy.easingSince == nil)
        #expect(checks.slowed.isEmpty)
    }

    @Test func aMomentOfCalmIsNotEnough() {
        var checks = easing([program("node", 40)])
        for _ in 0..<20 {
            #expect(checks.check(calm, [program("node", 0.1)]).restore.isEmpty)
            #expect(checks.check(calm, [program("node", 0.1)]).restore.isEmpty)
            #expect(checks.check(calm, [program("node", 30)]).restore.isEmpty)
        }
    }

    /// The load average is no criterion: programs that are slowed down queue for a few cores.
    @Test func itComesBackOnceThereIsRoomForAnOrdinaryBuild() {
        var checks = easing([program("node", 40)])
        #expect(checks.secondsUntilRestored(overloaded, [program("node", 8), program("vite", 7.5)]) == nil,
                "15.5 cores of work for ten")
        #expect(checks.secondsUntilRestored(overloaded, [program("node", 8), program("vite", 7)]) == 40)
    }

    @Test func theLightestComesBackFirst() {
        var checks = easing([program("node", 40), program("claude", 30)])
        let later = [program("node", 9), program("claude", 4), program("vite", 5)]
        #expect(checks.secondsUntilRestored(overloaded, later) == 40)
        #expect(checks.slowed.map(\.id) == ["node"], "with claude back there is no room for both")
        #expect(checks.secondsUntilRestored(overloaded, later) == nil)
    }

    @Test func aPartThatRunsAtFullSpeedAlreadyIsNotCountedTwice() {
        var checks = easing([program("node", 40)])
        // Two thirds of its processes are new and were started by somebody else, so they are at full speed.
        let mixed = program("node", 8, cpu: 6) { $0.yielding = 4 }
        var restored = 0
        for _ in 0..<5 {
            checks.time += 10
            restored += checks.check(calm, asTheyAre: [mixed, program("vite", 2, cpu: 2)]).restore.count
        }
        #expect(restored == 1, "14 cores of work with all of it at full speed")
    }

    @Test func eachRelapseMakesItWaitTwiceAsLong() {
        var checks = Checks()
        let heavy = [program("node", 40)], quiet = [program("node", 0.1)]
        var waits: [TimeInterval?] = []
        for _ in 0..<7 {
            #expect(checks.slowedDown(in: 2, heavy) == ["node"])
            waits.append(checks.secondsUntilRestored(calm, quiet))
        }
        #expect(waits == [40, 70, 130, 250, 490, 490, 490])
        // Ten quiet minutes later it starts from the beginning.
        for _ in 0..<61 { checks.check(calm, nil) }
        #expect(checks.slowedDown(in: 2, heavy) == ["node"])
        #expect(checks.secondsUntilRestored(calm, quiet) == 40)
    }

    @Test func aProgramThatStartsToPlayComesBackAtOnceAndIsLeftAlone() {
        var checks = easing([program("player", 40)])
        let playing = program("player", 40) { $0.use = [.audio, .awake] }
        #expect(checks.check(overloaded, [playing]) == Policy.Step(restore: ["player"]))
        // Between two songs nothing plays. It is still what the user listens to.
        #expect(checks.slowedDown(in: 29, [program("player", 40)]).isEmpty)
        #expect(checks.slowedDown(in: 2, [program("player", 40)]) == ["player"])
    }

    @Test func theLatestUseCountsWhicheverItWas() {
        var checks = Checks()
        let before = AppActivity.LastUse.until(checks.time - 240)
        var playing = app("player", 40, lastUse: before)
        playing.use = .audio
        #expect(checks.check(overloaded, [playing]) == Policy.Step())
        #expect(checks.slowedDown(in: 29, [app("player", 40, lastUse: before)]).isEmpty, "heard after it was in front")
        #expect(checks.slowedDown(in: 1, [app("player", 40, lastUse: before)]) == ["player"])
    }

    @Test func pausingForgetsWhatIsSlowedAndStartsOver() {
        var checks = easing([program("node", 40)])
        checks.policy.pause()
        checks.slowed = []
        #expect(checks.policy.easedIDs.isEmpty)
        #expect(checks.policy.easingSince == nil)
        #expect(checks.slowedDown(in: 1, [program("node", 40)]).isEmpty)
        #expect(checks.slowedDown(in: 1, [program("node", 40)]) == ["node"])
        #expect(checks.policy.leftAlone.isEmpty, "being away is not the user bringing it back")
    }
}

struct OverloadRespectTests {
    @Test func whatTheUserBringsBackIsLeftAloneUntilTheMacHasBeenCalmForAWhile() {
        var checks = Checks()
        let programs = [program("node", 40), program("vite", 10)]
        #expect(checks.slowedDown(in: 2, programs) == ["node"])
        checks.slowed = []
        #expect(checks.slowedDown(in: 60, programs) == ["vite"], "the next heaviest gives way instead")
        #expect(checks.policy.leftAlone == ["node"])
        // Nine minutes of calm are the same story, ten are over it.
        let quiet = [program("node", 1), program("vite", 0.1)]
        for _ in 0..<57 { checks.check(calm, quiet) }
        #expect(checks.slowed.isEmpty)
        #expect(checks.slowedDown(in: 4, programs) == ["vite"])
        for _ in 0..<10 { checks.check(calm, quiet) }
        #expect(checks.policy.leftAlone == ["node"], "the calm before that does not count any more")
        for _ in 0..<70 { checks.check(calm, quiet) }
        #expect(checks.policy.leftAlone.isEmpty)
        #expect(checks.slowedDown(in: 2, programs) == ["node"])
    }

    @Test func theUsersChoiceHoldsThroughTheWholeOverload() {
        var checks = Checks()
        let node = program("node", 40), vite = program("vite", 30)
        #expect(checks.slowedDown(in: 2, [node]) == ["node"])
        checks.slowed = []
        #expect(checks.slowedDown(in: 120, [node]).isEmpty, "though nothing else can be done about it")
        // Vite gives way instead, and the calm is owed to that.
        #expect(checks.slowedDown(in: 1, [node, vite]) == ["vite"])
        for _ in 0..<120 { checks.check(Policy.Vitals(busy: 1, load: 19), [node, vite]) }
        #expect(checks.policy.leftAlone == ["node"])
    }

    /// Nobody looks at the Mac meanwhile, so nobody knows it was calm.
    @Test func timeAwayIsNoCalm() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, [program("node", 40)]) == ["node"])
        checks.slowed = []
        checks.check(overloaded, [program("node", 40)])
        checks.check(calm, nil)
        checks.policy.pause()
        checks.time += 3600
        checks.check(calm, nil)
        #expect(checks.policy.leftAlone == ["node"])
    }

    @Test func aProgramThatHasEndedIsNotLeftAlone() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, [program("node", 40)]) == ["node"])
        checks.slowed = []
        #expect(checks.check(calm, []) == Policy.Step())
        #expect(checks.policy.leftAlone.isEmpty)
        #expect(checks.policy.easedIDs.isEmpty)
        #expect(checks.slowedDown(in: 2, [program("node", 40) { $0.processes = [key(70_001)] }]) == ["node"])
    }

    /// A build runs one compiler after another. Those that were slowed down are gone by the next check, and what starts the next
    /// ones is another program.
    @Test func theNextCompilersOfABuildFollowTheOnesBefore() {
        var checks = Checks()
        func compilers(_ check: Int) -> [Program] {
            [program("clang", 40) { $0.processes = Set((0..<40).map { key(pid_t(1000 + check * 100 + $0)) }) }, program("vite", 3)]
        }
        #expect(checks.check(overloaded, compilers(0)) == Policy.Step())
        #expect(checks.check(overloaded, compilers(1)) == Policy.Step(slowDown: ["clang"]))
        for check in 2..<20 {
            checks.slowed = []  // `ProcessControl` forgets a program once all the processes it slowed down have ended
            #expect(checks.check(overloaded, compilers(check)) == Policy.Step(slowAgain: ["clang"]))
        }
        #expect(checks.policy.leftAlone.isEmpty)
        #expect(checks.policy.easingSince == Date(timeIntervalSinceReferenceDate: 20), "it is one story")
        checks.slowed = []
        #expect(checks.check(calm, [program("vite", 3)]) == Policy.Step())
        #expect(checks.policy.easingSince == nil, "the build is over")
    }

    @Test func theNextCompilersKeepTheirSpeedOnceThereIsRoom() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, [program("clang", 40)]) == ["clang"])
        checks.slowed = []
        let few = program("clang", 5) { $0.processes = [key(70_002)] }
        for _ in 0..<3 { #expect(checks.check(overloaded, [few]) == Policy.Step()) }
        #expect(checks.check(overloaded, [few]) == Policy.Step(restore: ["clang"]))
    }

    @Test func theUserBringsBackABuildWhoseCompilersHaveChanged() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, [program("clang", 40)]) == ["clang"])
        checks.slowed = []
        let next = program("clang", 40) { $0.processes = [key(70_003)] }
        #expect(checks.check(overloaded, [next]) == Policy.Step(slowAgain: ["clang"]))
        checks.slowed = []  // though the next compiler is still there
        #expect(checks.slowedDown(in: 10, [next]).isEmpty)
        #expect(checks.policy.leftAlone == ["clang"])
    }

    /// `ProcessControl` brings an app back as soon as the user switches to it.
    @Test func switchingToASlowedAppIsUseWhichWearsOff() {
        var checks = Checks()
        let long = Date(timeIntervalSinceReferenceDate: -3600)
        #expect(checks.slowedDown(in: 2, [app("xcode", 40, lastUse: .until(long))]) == ["xcode"])
        checks.slowed = []
        #expect(checks.slowedDown(in: 30, [app("xcode", 40, lastUse: .now)]).isEmpty)
        #expect(checks.policy.leftAlone.isEmpty)
        let left = checks.time
        #expect(checks.slowedDown(in: 29, [app("xcode", 40, lastUse: .until(left))]).isEmpty)
        #expect(checks.slowedDown(in: 1, [app("xcode", 40, lastUse: .until(left))]) == ["xcode"])
    }

    @Test func whatTheUserSlowsDownIsTheirs() {
        var checks = Checks()
        checks.slowed = [SlowedProgram(id: "node", name: "node", reason: .user, since: checks.time)]
        #expect(checks.slowedDown(in: 4, [program("node", 40), program("vite", 30)]) == ["vite"])
        // Not all of it need be slow: what somebody else has started since runs at full speed.
        let mixed = program("node", 30) { $0.yielding = 10 }
        for _ in 0..<4 { #expect(checks.check(overloaded, asTheyAre: [mixed]).slowDown.isEmpty) }
        // They also choose Slow Down for one that is slowed down already.
        checks.slowed = checks.slowed.map { SlowedProgram(id: $0.id, name: $0.name, reason: .user, since: $0.since) }
        #expect(checks.secondsUntilRestored(calm, [program("node", 0.1), program("vite", 0.1)]) == nil, "only they undo that")
    }

    /// Nobody knows what the programs do now. What is slowed down stays so, and nothing is added.
    @Test func withoutASampleNothingChanges() {
        var checks = Checks()
        #expect(checks.slowedDown(in: 2, [program("node", 40)]) == ["node"])
        for _ in 0..<10 { #expect(checks.check(overloaded, nil) == Policy.Step()) }
        #expect(checks.policy.easedIDs == ["node"])
        checks.slowed = []
        #expect(checks.check(overloaded, nil) == Policy.Step())
        #expect(checks.policy.leftAlone == ["node"], "it may have been the user who brought it back")
    }

    @Test func oneNotificationInAnEpisodeAndNotTwiceInHalfAnHour() {
        var checks = Checks()
        let heavy = [program("node", 40), program("vite", 35), program("claude", 25)]
        var notified: [Bool] = []
        #expect(checks.slowedDown(in: 2, heavy) == ["node", "vite"])
        notified.append(checks.policy.notifies(at: checks.time))
        #expect(checks.slowedDown(in: 2, heavy) == ["claude"])
        notified.append(checks.policy.notifies(at: checks.time))
        #expect(notified == [true, false], "the same episode")

        while !checks.slowed.isEmpty { checks.check(calm, []) }
        #expect(checks.slowedDown(in: 2, heavy) == ["node", "vite"])
        notified = [checks.policy.notifies(at: checks.time)]
        checks.time += 30 * 60
        notified += [checks.policy.notifies(at: checks.time), checks.policy.notifies(at: checks.time + 3600)]
        #expect(notified == [false, true, false], "another episode, minutes later and half an hour later")
    }
}
