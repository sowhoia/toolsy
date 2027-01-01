import Foundation
import Testing
@testable import Toolsy

private func group(_ id: String, memory: UInt64? = 0, cpu: Double = 0, power: Double? = nil, processes: Int = 1, canQuit: Bool = false) -> ProcessGroup {
    ProcessGroup(id: id, name: id, icon: nil, memory: memory, cpu: cpu, processCount: processes, canQuit: canQuit,
                 applicationPID: canQuit ? 1 : nil, power: power)
}

private let megabyte: UInt64 = 1 << 20

private func order(_ top: [ProcessGroup], after previous: [String], by measure: ProcessMeasure = .memory) -> [String] {
    ProcessRow.order(top, previous: previous, by: measure).map(\.id)
}

struct ProcessRowTests {
    @Test func aRowKnowsItsPartOfTheHighest() {
        let share = { (cpu: Double, highest: Double?) in ProcessRow(group("a", cpu: cpu), measure: .cpu, highest: highest).share }
        #expect(share(200, 200) == 1 && share(50, 200) == 0.25)
        #expect(share(50.1, 200) == 0.25, "noise draws nothing anew")
        #expect(share(0, 0) == 0 && share(50, nil) == 0)
        #expect(ProcessRow(group("a", cpu: 5), measure: .cpu, highest: 5, hasEnded: true).share == 0)
    }

    @Test func valuesAreFormattedAsActivityMonitorShowsThem() {
        #expect(ProcessRow(group("a", memory: 1536 * megabyte), measure: .memory).value == Format.memory(1536 * megabyte))
        // 100 % is one core; a decimal only below 10 %.
        let digits = { (cpu: Double) in ProcessRow(group("a", cpu: cpu), measure: .cpu).value.filter(\.isNumber) }
        #expect(digits(153.4) == "153")
        #expect(digits(12.6) == "13")
        #expect(digits(4.4) == "44")
        #expect(digits(9.97) == "10", "not 10.0 %")
        #expect(digits(0) == "00")
    }

    @Test func energyIsShownInTenthsOfAWattOrNotAtAll() {
        let value = { (power: Double?) in ProcessRow(group("a", power: power), measure: .energy).value }
        let tenths = { (watts: Double) in
            Measurement(value: watts, unit: UnitPower.watts)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
        }
        #expect(value(2.34) == tenths(2.3) && value(12) == tenths(12))
        #expect(value(0.9014) == tenths(0.9), "not in thousandths, among others in watts")
        #expect(value(0.012) == "<" + tenths(0.1) && value(0) == value(0.012))
        #expect(value(nil) == "—", "unknown is not 0 W")
        #expect(!ProcessRow(group("a", power: 2, canQuit: true), measure: .energy).offersQuit)
    }

    @Test func severalProcessesAreCountedDiscreetly() {
        #expect(ProcessRow(group("a", processes: 1), measure: .memory).processCount == nil)
        #expect(ProcessRow(group("a", processes: 12), measure: .memory).processCount == "×12")
    }

    @Test func whatRunsAProgramStandsBesideTheirNumber() {
        var vite = group("vite", processes: 3)
        #expect(ProcessRow(vite, measure: .cpu).caption == "×3")
        vite.interpreter = "node"
        #expect(ProcessRow(vite, measure: .cpu).caption == "node ×3")
        vite.processCount = 1
        #expect(ProcessRow(vite, measure: .cpu).caption == "node")
        #expect(ProcessRow(group("a"), measure: .cpu).caption == nil)
    }

    @Test func whatHasEndedShowsAndOffersNothing() {
        let ended = ProcessRow(group("a", memory: 5, cpu: 5, processes: 3, canQuit: true), measure: .memory, hasEnded: true)
        #expect(ended.value == "—" && ended.caption == nil && !ended.offersQuit)
    }

    @Test func onlyAppsThatCanBeAskedToQuitOfferItAndOnlyInTheMemoryList() {
        #expect(ProcessRow(group("a", canQuit: true), measure: .memory).offersQuit)
        #expect(!ProcessRow(group("a", canQuit: false), measure: .memory).offersQuit)
        #expect(!ProcessRow(group("a", canQuit: true), measure: .cpu).offersQuit)
    }

    @Test func anotherUsersProcessShowsItsCPUAndOffersNothing() {
        // WindowServer, as the monitor publishes another user's process: no memory, no application.
        let windowServer = group("WindowServer", memory: nil, cpu: 23.4)
        #expect(ProcessRow(windowServer, measure: .cpu).value.filter(\.isNumber) == "23")
        #expect(!ProcessRow(windowServer, measure: .cpu).offersQuit)
        #expect(ProcessRow(windowServer, measure: .memory).value == "—")
        #expect(!ProcessRow(windowServer, measure: .memory).offersQuit)
    }
}

struct ProcessOrderTests {
    @Test func aFirstListFollowsTheData() {
        let top = [group("a", memory: 500 * megabyte), group("b", memory: 300 * megabyte), group("c", memory: 100 * megabyte)]
        #expect(order(top, after: []) == ["a", "b", "c"])
    }

    @Test func rowsKeepTheirPlacesUntilTheDifferenceIsNoticeable() {
        // b was shown above a; a now has 3 % more: noise.
        #expect(order([group("a", memory: 1030 * megabyte), group("b", memory: 1000 * megabyte)], after: ["b", "a"]) == ["b", "a"])
        // 20 % more: a moves up.
        #expect(order([group("a", memory: 1200 * megabyte), group("b", memory: 1000 * megabyte)], after: ["b", "a"]) == ["a", "b"])
        // Watts jump as CPU use does: 0.05 W is not even shown, 25 % is noise.
        #expect(order([group("a", power: 0.15), group("b", power: 0.10)], after: ["b", "a"], by: .energy) == ["b", "a"])
        #expect(order([group("a", power: 2.4), group("b", power: 2.0)], after: ["b", "a"], by: .energy) == ["b", "a"])
        #expect(order([group("a", power: 3.0), group("b", power: 2.0)], after: ["b", "a"], by: .energy) == ["a", "b"])
    }

    @Test func newRowsRiseAsFarAsTheyHaveMoreAndGoneRowsLeave() {
        let top = [group("new", memory: 4000 * megabyte), group("a", memory: 900 * megabyte), group("b", memory: 800 * megabyte),
                   group("small", memory: 100 * megabyte)]
        #expect(order(top, after: ["gone", "a", "b"]) == ["new", "a", "b", "small"])
        // A row far below its old place sinks past several rows at once.
        let shrunk = [group("b", memory: 900 * megabyte), group("c", memory: 800 * megabyte), group("a", memory: 10 * megabyte)]
        #expect(order(shrunk, after: ["a", "b", "c"]) == ["b", "c", "a"])
    }

    @Test func aRowIsNotHeldBackByOneThatHasALittleLess() {
        // 2.4 % is hardly more than the 0.5 % right above it, but it is than the rows at rest above that.
        let ranked = [group("busy", cpu: 2.4), group("light", cpu: 0.5), group("a"), group("b")]
        #expect(order(ranked, after: ["a", "b", "light", "busy"], by: .cpu) == ["busy", "a", "b", "light"])
        // It does not pass what has more on the way.
        let close = [group("top", cpu: 124), group("busy", cpu: 120), group("a", cpu: 100), group("b", cpu: 90)]
        #expect(order(close, after: ["a", "top", "b", "busy"], by: .cpu) == ["a", "top", "busy", "b"])
    }

    @Test func anotherUsersProcessRanksAmongTheUsersAppsByCPU() {
        let ranked = [group("WindowServer", memory: nil, cpu: 30), group("Browser", cpu: 12), group("Mail", cpu: 1)]
        #expect(ProcessRow.members(of: ranked, count: 2, previous: [], by: .cpu).map(\.id) == ["WindowServer", "Browser"])
        #expect(order(ranked, after: ["Browser", "Mail"], by: .cpu) == ["WindowServer", "Browser", "Mail"])
    }

    @Test func cpuNeedsAFewPercentOfACoreToReorder() {
        // Light use jumps by fractions of a percent from sample to sample.
        #expect(order([group("b", cpu: 2.5), group("a", cpu: 1)], after: ["a", "b"], by: .cpu) == ["a", "b"])
        #expect(order([group("b", cpu: 4), group("a", cpu: 1)], after: ["a", "b"], by: .cpu) == ["b", "a"])
        // Heavier use needs a quarter more.
        #expect(order([group("b", cpu: 120), group("a", cpu: 100)], after: ["a", "b"], by: .cpu) == ["a", "b"])
        #expect(order([group("b", cpu: 130), group("a", cpu: 100)], after: ["a", "b"], by: .cpu) == ["b", "a"])
    }
}

struct ProcessMembershipTests {
    private func members(_ ranked: [ProcessGroup], count: Int = 2, after previous: [String], by measure: ProcessMeasure = .cpu) -> [String] {
        ProcessRow.members(of: ranked, count: count, previous: previous, by: measure).map(\.id)
    }

    @Test func aFirstListTakesTheHighest() {
        #expect(members([group("a", cpu: 9), group("b", cpu: 5), group("c", cpu: 1)], after: []) == ["a", "b"])
        #expect(members([group("a", cpu: 9)], after: []) == ["a"], "fewer groups than rows")
        #expect(members([], after: ["a"]) == [])
    }

    @Test func aShownRowStaysUntilItsRivalHasNoticeablyMore() {
        // The fourth and fifth busiest apps of an idle Mac trade places with every sample.
        let noise = [group("a", cpu: 9), group("new", cpu: 0.41), group("old", cpu: 0.40)]
        #expect(members(noise, after: ["a", "old"]) == ["a", "old"])
        let clear = [group("a", cpu: 9), group("new", cpu: 6), group("old", cpu: 0.40)]
        #expect(members(clear, after: ["a", "old"]) == ["a", "new"], "6 % of a core against 0.4 % is no noise")
        // Memory: within 5 % of each other.
        let megabyte: UInt64 = 1 << 20
        let close = [group("a", memory: 900 * megabyte), group("new", memory: 204 * megabyte), group("old", memory: 200 * megabyte)]
        #expect(members(close, after: ["a", "old"], by: .memory) == ["a", "old"])
        let apart = [group("a", memory: 900 * megabyte), group("new", memory: 300 * megabyte), group("old", memory: 200 * megabyte)]
        #expect(members(apart, after: ["a", "old"], by: .memory) == ["a", "new"])
    }

    @Test func onlyRowsShownBeforeHoldOn() {
        let ranked = [group("a", cpu: 9), group("b", cpu: 0.41), group("c", cpu: 0.40), group("d", cpu: 0.39)]
        #expect(members(ranked, after: ["a"]) == ["a", "b"], "c was not shown: it has no place to keep")
        #expect(members(ranked, after: ["c", "d"]) == ["a", "c"],
                "a is far ahead and comes in; of the two shown rows the stronger holds on against b")
    }

    @Test func aRowThatLeftTheCandidatesIsGone() {
        #expect(members([group("a", cpu: 9), group("b", cpu: 5)], after: ["a", "quit"]) == ["a", "b"])
    }
}
