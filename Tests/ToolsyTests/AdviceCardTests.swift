import Foundation
import Testing
@testable import Toolsy

private let gigabyte: UInt64 = 1 << 30
private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let hour: TimeInterval = 60 * 60

private func member(_ pid: pid_t, memory: UInt64 = gigabyte, cpu: Double = 0, start: UInt64 = 1) -> ProcessMember {
    ProcessMember(key: ProcessKey(pid: pid, start: start), executable: "", parent: 1, memory: memory, cpu: cpu,
                  isLeftRunning: true)
}

private func group(_ id: String, _ members: [ProcessMember], role: ProcessRole = .program) -> ProcessGroup {
    ProcessGroup(id: id, name: id, icon: nil, memory: members.reduce(0) { $0 + ($1.memory ?? 0) }, cpu: 0,
                 processCount: members.count, canQuit: role == .app,
                 applicationPID: role == .app ? members.first?.key.pid : nil, role: role, members: members)
}

private func idle(_ name: String, _ pid: pid_t) -> Advice.IdleApp {
    Advice.IdleApp(group: group(name, [member(pid)], role: .app), lastUse: .until(now - 3 * hour))
}

private func left(_ name: String, _ members: ProcessMember...) -> Advice.LeftRunning {
    Advice.LeftRunning(group: group(name, members), members: members)
}

private func advice(_ id: String, _ kind: Advice.Kind) -> Advice {
    Advice(id: id, severity: .notice, kind: kind)
}

private let disk = StorageReading(volumeName: "", total: 500_000_000_000, available: 20_000_000_000)

struct AdviceListTests {
    private func card(_ id: String) -> Advice { advice(id, .diskNearlyFull(disk)) }

    private func order(_ ranked: [String], after previous: [String]) -> [String] {
        AdviceList.arranged(ranked.map(card), previous: previous).map(\.id)
    }

    @Test func theMostPressingComesFirst() {
        #expect(order(["a", "b", "c"], after: []) == ["a", "b", "c"])
    }

    /// Nothing jumps away under the pointer because something else has become more pressing.
    @Test func aCardOnScreenKeepsItsPlace() {
        #expect(order(["c", "a", "b"], after: ["a", "b", "c"]) == ["a", "b", "c"])
        #expect(order(["c", "a"], after: ["a", "b", "c"]) == ["a", "c"])
    }

    @Test func aNewCardComesBeforeTheFirstThatIsLessPressing() {
        #expect(order(["new", "a", "b"], after: ["a", "b"]) == ["new", "a", "b"])
        #expect(order(["a", "new", "b"], after: ["a", "b"]) == ["a", "new", "b"])
        #expect(order(["a", "b", "new"], after: ["b", "a"]) == ["b", "a", "new"])
        #expect(order(["b", "one", "two", "a"], after: ["a", "b"]) == ["one", "two", "a", "b"])
    }

    /// The page has a section of its own for it.
    @Test func whatIsSlowedDownIsNoCard() {
        let list = AdviceList()
        list.show([card("disk"), advice("slowed", .slowedDown([SlowedProgram(id: "a", name: "a", reason: .user, since: now)]))])
        #expect(list.cards.map(\.id) == ["disk"])
    }

    @Test func whatHasEndedLeavesItsCardBeforeTheNextSample() {
        let list = AdviceList()
        list.show([advice("idle", .idleApps([idle("Mail", 1), idle("Notes", 2)])),
                   advice("left-running", .leftRunning([left("node", member(3), member(4)), left("python", member(5))]))])
        list.remove([ProcessKey(pid: 1, start: 1), ProcessKey(pid: 3, start: 1), ProcessKey(pid: 5, start: 1)])
        #expect(list.cards == [advice("idle", .idleApps([idle("Notes", 2)])),
                               advice("left-running", .leftRunning([
                                   Advice.LeftRunning(group: group("node", [member(3), member(4)]), members: [member(4)])
                               ]))])
        // The next sample may still have been taken before.
        list.show([advice("idle", .idleApps([idle("Mail", 1), idle("Notes", 2)]))])
        #expect(list.cards == [advice("idle", .idleApps([idle("Notes", 2)]))])
        list.remove([ProcessKey(pid: 2, start: 1)])
        #expect(list.cards.isEmpty, "a card with nothing left to end has nothing to say")
    }

    /// The section “Slowed down” has it at once, so the card must not wait for the next sample either.
    @Test func whatIsSlowedDownNeedsNoSuggestionToSlowIt() {
        let list = AdviceList()
        let busy = ["node", "python"].map { advice("busy:\($0)", .busyInBackground(group($0, []), cpu: 200)) }
        list.show(busy)
        list.remove(slowed: ["node"])
        #expect(list.cards.map(\.id) == ["busy:python"])
        list.remove(slowed: [])
        #expect(list.cards.count == 2, "it has its full speed back and works as hard")
    }

    /// A process that has the pid of one that ended is another process.
    @Test func whatHasEndedIsToldByItsStartToo() {
        let list = AdviceList()
        list.show([advice("idle", .idleApps([idle("Mail", 1)]))])
        list.remove([ProcessKey(pid: 1, start: 7)])
        #expect(list.cards.count == 1)
    }

    /// The page glides when cards or rows come and go, and never for a number.
    @Test func theOutlineIsTheSameWhateverTheNumbers() {
        let list = AdviceList()
        list.show([advice("left-running", .leftRunning([left("node", member(3), member(4))]))])
        let outline = list.outline
        list.show([advice("left-running", .leftRunning([left("node", member(3, memory: 5 * gigabyte, cpu: 80), member(4))]))])
        #expect(list.outline == outline)
        list.show([advice("left-running", .leftRunning([left("node", member(3))]))])
        #expect(list.outline != outline)
    }

    /// Processes stand in the order they started: the memory they hold changes all the time.
    @Test func theRowsOfAProgramDoNotMove() {
        let old = member(9, memory: gigabyte, start: 10), new = member(2, memory: 4 * gigabyte, start: 20)
        let rows = LeftRunningCard.processes(of: [left("node", new, old), left("python", member(5))])
        #expect(rows.map(\.id.pid) == [9, 2, 5])
        #expect(rows.map(\.group.name) == ["node", "node", "python"])
    }
}

struct AdviceWordsTests {
    @Test func theDiskCardTellsWhatAScanHasFound() {
        let estimate = CleanUpEstimate(recommended: 12_000_000_000, total: 30_000_000_000, scanned: now)
        let scanned = AdviceWords.disk(disk, found: estimate)
        #expect(scanned.explanation == "20 GB are free. Clean Up has found 12 GB that can go.")
        #expect(scanned.reason == "20 GB free, 12 GB to clean up")
        let unknown = AdviceWords.disk(disk, found: nil)
        #expect(!unknown.explanation.contains("found"))
        #expect(unknown.reason == "20 GB free")
        let hardlyAnything = CleanUpEstimate(recommended: 40_000_000, total: 40_000_000, scanned: now)
        #expect(AdviceWords.disk(disk, found: hardlyAnything) == unknown, "40 MB help nobody")
    }

    @Test func theCostOfQuittingIsTold() {
        let text = AdviceWords.idle([idle("Mail", 1), idle("Notes", 2)])
        #expect(text.explanation.contains("hold 2 GB"))
        #expect(text.explanation.contains("no longer notifies you"))
        #expect(text.reason == "2 GB. Notifications will stop.")
    }

    @Test func theCostOfSlowingDownIsTold() {
        let words = AdviceWords.busy(cpu: 423, cores: 10, hasEfficiencyCores: true)
        #expect(words.reason == "4.2 of 10 cores. Work will take longer.")
        #expect(words.explanation
            == "In the background it uses 4.2 of 10 cores. Slowed down, it runs only on the efficiency cores and takes longer.")
        #expect(!AdviceWords.busy(cpu: 423, cores: 10, hasEfficiencyCores: false).explanation.contains("efficiency"), "an Intel Mac has none")
    }

    @Test func whatWasLeftRunningIsWeighed() {
        #expect(AdviceWords.leftRunning([left("node", member(1), member(2))]).explanation.hasSuffix("still holds 2 GB."))
        let quiet = AdviceWords.leftRunning([left("node", member(1, cpu: 9))])
        #expect(quiet.explanation.hasSuffix("still holds 1 GB."), "too little to say")
        #expect(quiet.reason == "1 GB in use")
        let busy = AdviceWords.leftRunning([left("node", member(1, cpu: 90)), left("vite", member(2, cpu: 60))])
        #expect(busy.explanation.hasSuffix("still holds 2 GB and uses 1.5 cores."))
        #expect(busy.reason == "2 GB and 1.5 cores in use")
    }

    @Test func sinceWhenAnAppIsUnused() {
        let since = now - 3 * hour, time = since.formatted(date: .omitted, time: .shortened)
        #expect(AdviceWords.unused(.until(since), now: now) == "Unused since \(time)")
        #expect(AdviceWords.unused(.sinceLaunch(since), now: now) == "Unused since \(time)")
        #expect(AdviceWords.unused(.sinceWatching(since), now: now) == "Unused since \(time) or earlier",
                "nobody can tell what was in front before Toolsy began to watch")
        #expect(AdviceWords.unused(.now, now: now) == "In use")
    }

    @Test func whereAProcessWorksAndSinceWhen() {
        let since = now - hour, time = since.formatted(date: .omitted, time: .shortened)
        #expect(AdviceWords.whereabouts(folder: "/Users/me/dev/site", started: since, now: now) == "site · since \(time)")
        #expect(AdviceWords.whereabouts(folder: "/", started: since, now: now) == "since \(time)",
                "the root folder is no place of work")
        #expect(AdviceWords.whereabouts(folder: "/Users/me/dev/site", started: nil, now: now) == "site")
        #expect(AdviceWords.whereabouts(folder: nil, started: nil, now: now) == "")
        #expect(AdviceWords.folderName("/Users/me", home: "/Users/me") == "~")
    }

    @Test func whoSlowedAProgramDown() {
        let since = now - hour, time = since.formatted(date: .omitted, time: .shortened)
        let byUser = SlowedProgram(id: "node", name: "node", reason: .user, since: since)
        let byGuard = SlowedProgram(id: "node", name: "node", reason: .overload, since: since)
        #expect(AdviceWords.slowed(byUser, now: now) == "By you, since \(time)")
        #expect(AdviceWords.slowed(byGuard, now: now) == "By Overload Protection, since \(time)")
    }

    @Test func aQuestionListsNoMoreThanFitsAndSaysHowManyMore() {
        let names = (1...12).map { "app \($0)" }
        #expect(AdviceWords.list(Array(names.prefix(10))) == Array(names.prefix(10)))
        #expect(AdviceWords.list(names) == names.prefix(9) + ["and others: 3"])
        #expect(AdviceWords.list([]).isEmpty)
        #expect(AdviceWords.list(["node", "vite", "node"]) == ["node ×2", "vite"])
        #expect(AdviceWords.list(names + ["app 1", "app 12"]) == ["app 1 ×2"] + names[1..<9] + ["and others: 4"])
    }
}

struct OptimizeFormatTests {
    /// Within 24 hours a time of day can be of no other day.
    @Test func aMomentIsATimeAndLaterADay() {
        let hours23 = now - 23 * hour, hours25 = now - 25 * hour
        #expect(Format.moment(hours23, now: now) == hours23.formatted(date: .omitted, time: .shortened))
        #expect(Format.moment(hours25, now: now) == hours25.formatted(.dateTime.day().month(.abbreviated)))
    }

    @Test func aSentenceNamesThreeAtMostAndNoneTwice() {
        #expect(Format.names(["a"]) == "a")
        #expect(Format.names(["a", "b", "a", "c"]) == "a, b, c")
        #expect(Format.names(["a", "b", "c", "d"]) == "a, b, c…")
    }

    /// Russian then has one form for all of them.
    @Test func coresAndTimesAlwaysHaveTheirDecimal() {
        #expect(Format.tenths(6) == 6.0.formatted(.number.precision(.fractionLength(1))))
        #expect(Format.tenths(4.23) == 4.2.formatted())
    }
}
