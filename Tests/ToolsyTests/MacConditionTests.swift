import Foundation
import Testing
@testable import Toolsy

private let gigabyte: UInt64 = 1 << 30

private enum Disk {
    /// A startup disk of 500 GB with so many gigabytes free.
    static func free(_ gigabytes: Double) -> StorageReading {
        StorageReading(volumeName: "", total: 500_000_000_000, available: Int64(gigabytes * 1_000_000_000))
    }
}

private extension MacConditionRule.Reading {
    /// A Mac with ten cores, 16 GB of memory and a disk of 500 GB, on which all is well.
    static let calm = MacConditionRule.Reading(
        time: Date(timeIntervalSinceReferenceDate: 800_000_000), busy: 0.2, load: 2,
        memory: MemoryReading(used: 8 * gigabyte, total: 16 * gigabyte, app: 0, wired: 0, compressed: 0, cachedFiles: 0, free: 0,
                              swapUsed: 0, pressure: .normal),
        storage: Disk.free(200)
    )

    /// Full cores and `load` programs that want one.
    mutating func work(load: Double) {
        (busy, self.load) = (1, load)
    }
}

/// The rule on one Mac, second by second.
private struct Watched {
    var rule = MacConditionRule(cores: 10)
    var reading = MacConditionRule.Reading.calm

    init(_ change: (inout MacConditionRule.Reading) -> Void = { _ in }) {
        change(&reading)
    }

    /// The condition after `seconds` more, with a reading a second.
    @discardableResult
    mutating func condition(after seconds: Int = 1,
                            _ change: (inout MacConditionRule.Reading) -> Void = { _ in }) -> MacCondition {
        change(&reading)
        var condition = MacCondition.busy
        for _ in 0..<seconds {
            reading.time += 1
            condition = rule.step(reading)
        }
        return condition
    }
}

struct MacConditionTests {
    // MARK: What is true

    @Test func aMacWithRoomEverywhereRunsSmoothly() {
        var mac = Watched()
        #expect(mac.condition() == .smooth(free: 200_000_000_000))
        #expect(mac.rule.waiting == 0)
        #expect(mac.condition { $0.storage = nil } == .smooth(free: nil), "the disk has not been read yet")
    }

    /// The Mac of the day this was written for: ten cores and a load of 61.
    @Test func sixTimesTheWorkIsAnOverload() {
        var mac = Watched { $0.work(load: 61) }
        #expect(mac.condition() == .overloaded(times: 6.1))
        #expect(mac.rule.waiting == 5.1)
    }

    @Test func fullCoresWithoutAQueueAreNoOverload() {
        var mac = Watched { $0.work(load: 11) }
        #expect(mac.condition() == .busy)
        #expect(mac.rule.waiting == 0.1)
    }

    /// The load average remembers a minute: after a build has ended it says 30 while nothing runs any more.
    @Test func aLoadOfThePastIsNoOverload() {
        var mac = Watched { ($0.busy, $0.load) = (0.3, 30) }
        #expect(mac.condition() == .smooth(free: 200_000_000_000))
        #expect(mac.rule.waiting == 0)
    }

    /// Opening the panel fills the cores for a moment, and the load average does not follow.
    @Test func coresThatAreFullForAMomentAreNotWorthAWord() {
        var mac = Watched { ($0.busy, $0.load) = (1, 4) }
        #expect(mac.condition() == .smooth(free: 200_000_000_000))
    }

    @Test(arguments: [(ProcessInfo.ThermalState.nominal, false), (.fair, false), (.serious, true), (.critical, true)])
    func aMacIsHotOnceMacOSSlowsItDown(state: ProcessInfo.ThermalState, isHot: Bool) {
        var mac = Watched { $0.thermalState = state }
        #expect((mac.condition() == .hot) == isHot)
    }

    @Test func memoryIsShortUnderPressureOrWithMuchOfItOnTheDisk() {
        var pressed = Watched { $0.memory.pressure = .warning }
        #expect(pressed.condition() == .memoryShort(swapped: nil), "nothing worth a word is on the disk")
        var swapping = Watched { $0.memory.swapUsed = 5 * gigabyte }
        #expect(swapping.condition() == .memoryShort(swapped: 5 * gigabyte))
        var swapped = Watched { $0.memory.swapUsed = 3 * gigabyte }
        #expect(swapped.condition() == .smooth(free: 200_000_000_000), "macOS puts away a gigabyte or two at any time")
    }

    /// The limits are those of the advice, so the headline and the card come together: a tenth of a disk of 500 GB.
    @Test func theDiskIsNearlyFullFromTheLimitOfTheAdviceOn() {
        var mac = Watched { $0.storage = Disk.free(50) }
        #expect(mac.condition() == .smooth(free: 50_000_000_000))
        #expect(mac.condition { $0.storage = Disk.free(49) } == .diskNearlyFull(Disk.free(49)))
    }

    // MARK: The worst comes first

    @Test func theWorstThatIsTrueIsSaid() {
        var mac = Watched {
            $0.work(load: 40)
            $0.thermalState = .serious
            $0.memory.pressure = .critical
            $0.storage = Disk.free(5)
        }
        #expect(mac.condition() == .memoryShort(swapped: nil), "critical pressure can end apps")
        mac.reading.memory.pressure = .warning
        #expect(mac.condition(after: 31) == .overloaded(times: 4))
        #expect(mac.condition { ($0.busy, $0.load) = (0.2, 2) } == .hot)
        #expect(mac.condition { $0.thermalState = .nominal } == .diskNearlyFull(Disk.free(5)))
        #expect(mac.condition { $0.storage = Disk.free(30) } == .memoryShort(swapped: nil),
                "a disk with some room left can wait")
        mac.reading.memory.pressure = .normal
        #expect(mac.condition(after: 31) == .diskNearlyFull(Disk.free(30)))
        mac.reading.storage = Disk.free(200)
        #expect(mac.condition { $0.work(load: 9) } == .busy)
    }

    // MARK: No flicker

    @Test func anOverloadHoldsUntilTheWorkHasComeWellDown() {
        var mac = Watched { $0.work(load: 19) }
        #expect(mac.condition() == .busy)
        #expect(mac.condition { $0.load = 21 } == .overloaded(times: 2.1))
        #expect(mac.condition { $0.load = 19 } == .overloaded(times: 1.9))
        #expect(mac.condition { $0.load = 15.2 } == .overloaded(times: 1.5))
        #expect(mac.condition { $0.load = 14 } == .busy)
        #expect(mac.condition { $0.load = 19 } == .busy, "and is not back at once")
    }

    @Test func coresThatAreFullStaySoWhenTheyRestForASecond() {
        var mac = Watched { $0.work(load: 9) }
        #expect(mac.condition() == .busy)
        #expect(mac.condition { ($0.busy, $0.load) = (0.8, 6.5) } == .busy)
        #expect(mac.condition { $0.busy = 0.5 } == .smooth(free: 200_000_000_000))
    }

    @Test func thePressureCountsUntilItHasBeenNormalForAWhile() {
        var mac = Watched { $0.memory.pressure = .warning }
        mac.condition()
        mac.reading.memory.pressure = .normal
        #expect(mac.condition(after: 29) == .memoryShort(swapped: nil))
        #expect(mac.condition() == .smooth(free: 200_000_000_000))
    }

    @Test func aDiskIsNearlyFullUntilThereIsClearlyMoreRoom() {
        var mac = Watched { $0.storage = Disk.free(49) }
        #expect(mac.condition() == .diskNearlyFull(Disk.free(49)))
        #expect(mac.condition { $0.storage = Disk.free(60) } == .diskNearlyFull(Disk.free(60)))
        #expect(mac.condition { $0.storage = Disk.free(63) } == .smooth(free: 63_000_000_000))
        #expect(mac.condition { $0.storage = Disk.free(60) } == .smooth(free: 60_000_000_000))
    }

    @Test func theAmountOnTheDiskIsSaidInCalmSteps() {
        var mac = Watched { $0.memory.swapUsed = 5 * gigabyte }
        #expect(mac.condition() == .memoryShort(swapped: 5 * gigabyte))
        #expect(mac.condition { $0.memory.swapUsed += gigabyte / 10 } == .memoryShort(swapped: 5 * gigabyte))
        #expect(mac.condition { $0.memory.swapUsed = 6 * gigabyte } == .memoryShort(swapped: 6 * gigabyte))
        #expect(mac.condition { $0.memory.swapUsed = 0 } == .smooth(free: 200_000_000_000))
    }

    /// Freeing memory works by raising the pressure: that is not the Mac's trouble.
    @Test func thePressureToolsyRaisesItselfSaysNothing() {
        var mac = Watched { ($0.isReclaimingMemory, $0.memory.pressure) = (true, .critical) }
        #expect(mac.condition(after: 3) == .smooth(free: 200_000_000_000))
        mac.reading.isReclaimingMemory = false
        #expect(mac.condition(after: 4) == .smooth(free: 200_000_000_000), "the reading can be a moment old")
        #expect(mac.condition(after: 1) == .memoryShort(swapped: nil), "this is no longer Toolsy's doing")
    }

    @Test func aMacWithoutKnownCoresIsNotDividedByZero() {
        var rule = MacConditionRule(cores: 0)
        #expect(rule.step(.calm) == .smooth(free: 200_000_000_000))
    }
}

struct MacConditionWordsTests {
    @Test func theHeadlineAndTheFactsBehindIt() {
        #expect(MacCondition.overloaded(times: 6.1).headline == String(localized: "The processor is overloaded"))
        #expect(MacCondition.overloaded(times: 6).sentence.contains(6.0.formatted(.number.precision(.fractionLength(1)))))
        #expect(MacCondition.smooth(free: 212_000_000_000).sentence.contains(Format.storage(212_000_000_000)))
        #expect(MacCondition.memoryShort(swapped: 5 * gigabyte).sentence.contains(Format.memory(5 * gigabyte)))
    }

    /// Below 10 GB it is as serious as the alert about it.
    @Test func aDiskWithHardlyAnyRoomIsSaidToEndangerWork() {
        let low = MacCondition.diskNearlyFull(Disk.free(9))
        let little = MacCondition.diskNearlyFull(Disk.free(20))
        #expect(low.headline == little.headline)
        #expect(low.sentence != little.sentence)
        #expect(storageTint(Disk.free(9)) == .red)
        #expect(storageTint(Disk.free(20)) == .orange)
    }

    @Test func theQueueUnderTheRingHasRoomForAnyNumber() {
        #expect(MacCondition.queue(0) == String(localized: "Nothing waiting"))
        #expect(MacCondition.queue(5.1).hasPrefix(5.1.formatted()))
        #expect(MacCondition.queue(18.8).hasPrefix("19 "))
    }
}
