import SwiftUI
import Testing
@testable import Toolsy

struct TintTests {
    @Test func namesLevelsAndHexResolve() {
        #expect(Tint.color("teal") == .teal)
        #expect(Tint.color(" Blue ") == .blue)
        #expect(Tint.color("ok") == StatusLevel.ok.color)
        #expect(Tint.color("error") == .red)
        #expect(Tint.color("#FF0000") == Color(.sRGB, red: 1, green: 0, blue: 0))
        #expect(Tint.color("#00ff7f") == Color(.sRGB, red: 0, green: 1, blue: 127.0 / 255))
    }

    @Test func invalidValuesFallBack() {
        for value in [nil, "", "magenta", "#12345", "#1234567", "#GG0000", "#+12345", "123456"] {
            #expect(Tint.color(value, fallback: .purple) == .purple, "\(value ?? "nil")")
        }
    }
}

struct LabelOnTintTests {
    @Test func onlyLightTintsTakeADarkLabel() {
        for scheme in [ColorScheme.light, .dark] {
            #expect(Color.yellow.prefersDarkLabel(in: scheme))
            for tint in [Color.blue, .red, .green, .orange, .purple] {
                #expect(!tint.prefersDarkLabel(in: scheme), "\(tint) \(scheme)")
            }
        }
        // Teal is mid-tone in Light Mode and light in Dark Mode, where white on it is unreadable.
        #expect(!Color.teal.prefersDarkLabel(in: .light))
        #expect(Color.teal.prefersDarkLabel(in: .dark))
    }
}

struct InstrumentScaleTests {
    @Test func theMarksRiseAroundANeedle() {
        let lifts = InstrumentRuler.lifts([0.2, 0.9])
        #expect(lifts.count == InstrumentRuler.marks)
        #expect(lifts[20] == 1 && lifts[90] == 1)
        #expect(lifts[18] > lifts[15] && lifts[15] > lifts[12])
        #expect(lifts[55] < 0.001)
    }

    @Test func aNeedleThatHasNotBeenReadLiftsNothing() {
        #expect(InstrumentRuler.lifts([InstrumentRuler.unread]).allSatisfy { $0 < 0.001 })
    }

    @Test func aNameStandsUnderItsNeedleWhereItHasRoom() {
        #expect(InstrumentRuler.places(for: [60, 200], widths: [30, 50], spacing: 8, in: 350) == [60, 200])
    }

    @Test func namesThatWouldTouchGiveWayToBothSides() {
        // In the order of the needles, not of the list.
        let places = InstrumentRuler.places(for: [204, 100, 196], widths: [40, 30, 40], spacing: 8, in: 350)
        #expect(places == [224, 100, 176])
    }

    @Test func headsThatWouldRunIntoOneAnotherEndAtDifferentLevels() {
        #expect(InstrumentRuler.levels(for: [100, 200, 300], clearance: 8) == [0, 0, 0])
        #expect(InstrumentRuler.levels(for: [203, 100, 200], clearance: 8) == [1, 0, 0])
        #expect(InstrumentRuler.levels(for: [200, 200, 200], clearance: 8) == [0, 1, 2])
        // The third is far enough from the first to end where that one does.
        #expect(InstrumentRuler.levels(for: [200, 205, 210], clearance: 8) == [0, 1, 0])
    }

    @Test func noNameLeavesTheScale() {
        #expect(InstrumentRuler.places(for: [349, 340, 1], widths: [40, 60, 30], spacing: 8, in: 350) == [330, 272, 15])
        #expect(InstrumentRuler.places(for: [], widths: [], spacing: 8, in: 350).isEmpty)
    }
}

struct FormatNumberTests {
    @Test func decimalsFollowTheStep() {
        let locale = Locale.current
        #expect(formatNumber(3, step: 1) == 3.formatted(.number.precision(.fractionLength(0)).locale(locale)))
        #expect(formatNumber(0.25, step: 0.25, unit: " s") == 0.25.formatted(.number.precision(.fractionLength(2))) + " s")
        #expect(formatNumber(42, unit: "%") == "42%")
    }
}

struct SampleHistoryTests {
    @Test func timeStaysWithItsSampleAcrossRejectedReadingsEvictionAndClockChanges() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var history = SampleHistory(capacity: 3)
        for (offset, value) in [1.0, 2, .nan, 4, .infinity, 6].enumerated() {
            history.append(value, at: start.addingTimeInterval(Double(offset)))
        }
        #expect(history.values == [2, 4, 6])
        #expect(history.dates == [1, 3, 5].map { start.addingTimeInterval($0) })
        history.append(7, at: start)
        #expect(history.values == [7] && history.dates == [start])
        history.removeAll()
        #expect(history.dates.isEmpty)
    }

    @Test func aPausedPlotKeepsBothLinesAndUsesElapsedTimeInsteadOfAssumingOneSamplePerSecond() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var download = SampleHistory(capacity: 300), upload = download
        for second in [0.0, 3, 60, 100, 241, 300, 301] {
            let date = start.addingTimeInterval(second)
            download.append(second, at: date)
            upload.append(second * 2, at: date)
        }
        let minute = ActivityReadings(download, "Down", seconds: 60, second: upload, label: "Up")
        let five = ActivityReadings(download, "Down", seconds: 300)
        download.append(999, at: start.addingTimeInterval(505))
        upload.removeAll()
        #expect(minute.dates.first == start.addingTimeInterval(241))
        #expect(minute.dates.last == start.addingTimeInterval(301))
        #expect(minute.lines.map(\.values) == [[241, 300, 301], [482, 600, 602]])
        #expect(five.lines.first?.values == [3, 60, 100, 241, 300, 301])
        #expect(ActivityReadings(upload, "Up", seconds: 60).dates.isEmpty)
        #expect(ActivityReadings(download, "Down", seconds: 60).lines.first?.values == [999])
    }

    @Test func keepsTheNewestSamples() {
        var history = SampleHistory(capacity: 3)
        for value in [1.0, 2, 3, 4, .nan, 5] { history.append(value) }
        #expect(history.values == [3, 4, 5])
        history.removeAll()
        #expect(history.values.isEmpty && history.capacity == 3)
    }
}

struct SystemReadingTests {
    @Test func cpuLoadNeedsABaselineAndStaysInRange() async throws {
        let sampler = CPUSampler()
        #expect(sampler.sample() == nil)
        try await Task.sleep(for: .milliseconds(200))
        let load = try #require(sampler.sample())
        #expect((0...1).contains(load.total))
        #expect(load.cores.count == ProcessInfo.processInfo.processorCount)
    }

    @Test func memoryUsedIsAppWiredAndCompressed() throws {
        let memory = try #require(MemoryReading.read())
        #expect(memory.used == memory.app + memory.wired + memory.compressed)
        #expect(memory.used <= memory.total)
        #expect(memory.total == ProcessInfo.processInfo.physicalMemory)
    }

    @Test func networkRatesNeedABaseline() {
        let sampler = NetworkSampler()
        #expect(sampler.sample() == nil)
        #expect(NetworkSampler.readCounters() != nil)
    }

    @Test func startupVolumeHasSpace() throws {
        let storage = try StorageReading.readStartupVolume()
        #expect(storage.total > 0)
        #expect((0...storage.total).contains(storage.available))
    }
}

struct StepDecimalsTests {
    @Test func stepsAreWrittenExactly() {
        let two = { (value: Double) in value.formatted(.number.precision(.fractionLength(2))) }
        let one = { (value: Double) in value.formatted(.number.precision(.fractionLength(1))) }
        #expect(formatNumber(0.75, step: 0.25) == two(0.75))
        #expect(formatNumber(1.5, step: 0.5) == one(1.5))
        #expect(formatNumber(2, step: 1.5) == one(2))
    }
}

/// The interfaces the system knows, as `InterfaceNames` reads them.
private final class KnownInterfaces {
    var names = ["en0": "Wi-Fi"]
    private(set) var reads = 0

    func read() -> [String: String] {
        reads += 1
        return names
    }
}

struct PrimaryInterfaceTests {
    @Test func theIPv4EntryNamesItAndTheIPv6OneOnANetworkWithoutIPv4() {
        let ipv4: [String: Any] = ["PrimaryInterface": "en0", "Router": "192.168.0.1"]
        let ipv6: [String: Any] = ["PrimaryInterface": "en7", "Router": "fe80::1"]
        #expect(NetworkSampler.primaryInterfaceName(ipv4: ipv4, ipv6: ipv6) == "en0")
        #expect(NetworkSampler.primaryInterfaceName(ipv4: nil, ipv6: ipv6) == "en7")
        #expect(NetworkSampler.primaryInterfaceName(ipv4: ["Router": "192.168.0.1"], ipv6: ipv6) == "en7")
        #expect(NetworkSampler.primaryInterfaceName(ipv4: nil, ipv6: nil) == nil)
        #expect(NetworkSampler.primaryInterfaceName(ipv4: "en0", ipv6: ["PrimaryInterface": 7]) == nil)
    }

    @Test func namesAreReadAgainForAnInterfaceTheyLack() {
        let known = KnownInterfaces()
        var names = InterfaceNames(read: known.read)
        #expect(names.displayName(of: "en0") == "Wi-Fi")
        #expect(names.displayName(of: "en0") == "Wi-Fi")
        #expect(known.reads == 1, "read once")

        // An adapter plugged in after the names were read.
        known.names["en7"] = "USB 10/100/1000 LAN"
        #expect(names.displayName(of: "en7") == "USB 10/100/1000 LAN")
        #expect(known.reads == 2)

        // A tunnel never has a name of its own: it is a VPN, and not worth reading the names again for.
        #expect(names.displayName(of: "utun4") == "VPN")
        #expect(names.displayName(of: "ipsec0") == "VPN")
        #expect(known.reads == 2)

        // Still unknown after reading again: its BSD name.
        #expect(names.displayName(of: "en9") == "en9")
        #expect(known.reads == 3)
    }
}

struct BatteryHealthTests {
    /// The `AppleSmartBattery` entry of an Apple silicon MacBook (`ioreg -rn AppleSmartBattery`).
    private let entry: [String: Int64] = ["DesignCapacity": 4629, "NominalChargeCapacity": 4399, "AppleRawMaxCapacity": 4272,
                                          "MaxCapacity": 100, "CycleCount": 150]

    @Test func maximumCapacityIsTheFullChargeOverTheDesignCapacity() {
        #expect(BatteryReader.maximumCapacity { entry[$0] } == 4399.0 / 4629)
        var raw = entry
        raw["NominalChargeCapacity"] = nil
        #expect(BatteryReader.maximumCapacity { raw[$0] } == 4272.0 / 4629, "without the normalized figure, the raw one")
        // A new battery may hold a little more than it was designed for.
        let new: [String: Int64] = ["DesignCapacity": 4629, "NominalChargeCapacity": 4700]
        #expect(BatteryReader.maximumCapacity { new[$0] } == 4700.0 / 4629)
    }

    @Test func onMacOS27TheCapacitiesAreReadFromBatteryData() {
        // macOS 27 has them only in the entry's BatteryData; where the entry has them too, the entry's come first.
        let batteryData: [String: Int64] = ["DesignCapacity": 4629, "NominalChargeCapacity": 4262, "AppleRawMaxCapacity": 4135]
        #expect(BatteryReader.maximumCapacity({ _ in nil }, fallback: { { batteryData[$0] } }) == 4262.0 / 4629)
        #expect(BatteryReader.maximumCapacity({ entry[$0] }, fallback: { { batteryData[$0] } }) == 4399.0 / 4629)
        #expect(BatteryReader.maximumCapacity({ _ in nil }, fallback: { nil }) == nil)
    }

    @Test func withoutBothCapacitiesItIsUnknown() {
        let entries: [[String: Int64]] = [
            ["DesignCapacity": 4629, "MaxCapacity": 100],  // only a percentage of the full charge
            ["NominalChargeCapacity": 4399, "AppleRawMaxCapacity": 4272],
            ["DesignCapacity": 0, "NominalChargeCapacity": 4399],
            ["DesignCapacity": 4629, "NominalChargeCapacity": 0],
            [:],
        ]
        for entry in entries {
            #expect(BatteryReader.maximumCapacity { entry[$0] } == nil, "\(entry)")
        }
    }

    @Test func fallsBackToBatteryDataWhenTopLevelCapacitiesAreMissing() {
        var fallbackCalls = 0
        let nested = entry
        let ratio = BatteryReader.maximumCapacity(
            { _ in nil },
            fallback: {
                fallbackCalls += 1
                return { nested[$0] }
            }
        )
        #expect(ratio == 4399.0 / 4629)
        #expect(fallbackCalls == 1)

        // When top-level properties are present, the BatteryData fallback is not queried.
        var skippedCalls = 0
        let direct = BatteryReader.maximumCapacity(
            { entry[$0] },
            fallback: {
                skippedCalls += 1
                return { nested[$0] }
            }
        )
        #expect(direct == 4399.0 / 4629)
        #expect(skippedCalls == 0)

        // Raw fallback inside BatteryData when NominalChargeCapacity is absent.
        var rawOnly = entry
        rawOnly["NominalChargeCapacity"] = nil
        #expect(BatteryReader.maximumCapacity({ _ in nil }, fallback: { { rawOnly[$0] } }) == 4272.0 / 4629)
    }

    @Test(.enabled("on a Mac with a battery") { BatteryReader.isPresent })
    func thisMacReportsItsBatteryHealth() throws {
        let reading = try #require(BatteryReader().read())
        let capacity = try #require(reading.maximumCapacity)
        #expect((0.3...1.2).contains(capacity))
        #expect(reading.cycleCount != nil)
    }
}

struct FittedRowTests {
    private func item(_ ideal: CGFloat, _ order: Int?) -> FittedRow.Item {
        FittedRow.Item(ideal: ideal, least: 28, collapseOrder: order)
    }

    @Test func controlsThatFitShareWhatIsLeft() {
        #expect(FittedRow.widths(of: [item(60, 0), item(80, nil)], in: 200) == [90, 110])
        #expect(FittedRow.widths(of: [], in: 200).isEmpty)
    }

    @Test func buttonsBecomeSymbolsBeforeTogglesAndPickersNever() {
        // A button, a picker and a toggle that do not all fit: the button gives up its text.
        #expect(FittedRow.widths(of: [item(134, 0), item(64, nil), item(138, 1)], in: 300) == [28, 99, 173])
        // Still too narrow: the toggle too.
        #expect(FittedRow.widths(of: [item(134, 0), item(64, nil), item(138, 1)], in: 150) == [28, 94, 28])
        // Of two alike the wider one goes first.
        #expect(FittedRow.widths(of: [item(80, 0), item(120, 0)], in: 180) == [152, 28])
    }

    @Test func whatHasOnlyItsTextSharesWhatThereIs() {
        #expect(FittedRow.widths(of: [item(100, nil), item(100, nil)], in: 150) == [75, 75])
        #expect(FittedRow.widths(of: [item(60, 0)], in: 40) == [28], "a symbol does not stretch")
    }
}

/// Where a tile dragged over the grids of a page goes.
@MainActor
struct TileBoardTests {
    private final class Received {
        var calls: [String] = []
    }

    private func grid(_ keys: [String], shape: GridShape = .tiles, y: CGFloat, height: CGFloat, takes: @escaping (String) -> Bool = { _ in true },
                      received: Received = Received()) -> TileBoard.Grid {
        TileBoard.Grid(geometry: GridGeometry(width: 336, tileHeight: shape.emptyRowHeight, shape: shape),
                       frame: CGRect(x: 0, y: y, width: 336, height: height), tiles: keys.map { ($0, TileSpan(columns: 1)) },
                       span: { takes($0) ? TileSpan(columns: 1) : nil }, face: { _, _ in AnyView(EmptyView()) },
                       receive: { key, position, among in received.calls.append("\(key)@\(position) of \(among.joined(separator: ","))") })
    }

    @Test func aTileGoesIntoTheClosestGridThatTakesIt() {
        let grids = ["top": grid(["a", "b"], y: 0, height: 88, takes: { $0 != "x" }), "list": grid(["m", "n"], shape: .icons, y: 130, height: 86)]
        #expect(TileBoard.target(for: "m", at: CGPoint(x: 20, y: 40), in: grids) == TileBoard.Target(grid: "top", index: 0))
        #expect(TileBoard.target(for: "m", at: CGPoint(x: 130, y: 170), in: grids) == TileBoard.Target(grid: "list", index: 1))
        // In the title between two lists it belongs to the nearer one.
        #expect(TileBoard.target(for: "m", at: CGPoint(x: 20, y: 95), in: grids)?.grid == "top")
        #expect(TileBoard.target(for: "m", at: CGPoint(x: 20, y: 125), in: grids)?.grid == "list")
        // A widget has no place in the list, nor a tile far from all grids.
        #expect(TileBoard.target(for: "x", at: CGPoint(x: 20, y: 40), in: grids) == nil)
        #expect(TileBoard.target(for: "m", at: CGPoint(x: 420, y: 40), in: grids) == nil)
    }

    @Test func aDropTellsTheGridItLandsIn() {
        let board = TileBoard(), top = Received(), list = Received(), owner = UUID()
        board.reduceMotion = true
        board.update("top", grid(["a", "b"], y: 0, height: 88, received: top), by: owner)
        board.update("list", grid(["m", "n"], y: 130, height: 88, received: list), by: owner)
        board.lift("m", from: "list", at: 0, frame: CGRect(x: 0, y: 130, width: 107, height: 88), location: CGPoint(x: 50, y: 170))
        #expect(board.drag?.target == TileBoard.Target(grid: "list", index: 0))
        board.drag(to: CGPoint(x: 160, y: 40))
        #expect(board.drag?.target == TileBoard.Target(grid: "top", index: 1))
        // The grid it left keeps its height, so nothing moves under the pointer.
        #expect(board.reservedHeights["list"] == 88)
        board.drop()
        #expect(top.calls == ["m@1 of a,b"] && list.calls.isEmpty)
        #expect(board.drag == nil, "nothing on screen to glide: it is in its place at once")
    }

    @Test func aTileLetGoWhereItWasOrOutsideMovesNothing() {
        let board = TileBoard(), received = Received(), owner = UUID()
        board.update("list", grid(["m", "n"], y: 0, height: 88, received: received), by: owner)
        for location in [CGPoint(x: 52, y: 45), CGPoint(x: 900, y: 45)] {
            board.lift("m", from: "list", at: 0, frame: CGRect(x: 0, y: 0, width: 107, height: 88), location: CGPoint(x: 50, y: 40))
            board.drag(to: location)
            #expect(board.drag?.isInside == (location.x < 336))
            board.drop()
            #expect(received.calls.isEmpty)
        }
    }

    @Test func aViewThatGoesAwayTakesNoGridOfAnotherAlong() {
        let board = TileBoard(), old = UUID(), new = UUID()
        board.update("list", grid(["m"], y: 0, height: 88), by: old)
        board.update("list", grid(["m"], y: 0, height: 88), by: new)
        board.remove("list", by: old)
        board.lift("m", from: "list", at: 0, frame: CGRect(x: 0, y: 0, width: 107, height: 88), location: .zero)
        #expect(board.drag != nil)
    }

    @Test func thePageScrollsForATileAtItsEdge() {
        let viewport = CGRect(x: 0, y: 50, width: 336, height: 600)
        #expect(TileBoard.scrollSpeed(at: 300, in: viewport) == 0)
        #expect(TileBoard.scrollSpeed(at: 60, in: viewport) < TileBoard.scrollSpeed(at: 80, in: viewport))
        #expect(TileBoard.scrollSpeed(at: 80, in: viewport) < 0)
        #expect(TileBoard.scrollSpeed(at: 640, in: viewport) > 0)
        #expect(TileBoard.scrollSpeed(at: 10, in: CGRect(x: 0, y: 0, width: 336, height: 90)) == 0, "a page that small is all edge")
    }
}

struct TickScaleTests {
    @Test func aScaleEndsWhereItsLengthDoes() {
        for length in stride(from: 40.0, through: 320, by: 7) {
            let scale = TickScale(length: length, isClosed: false)
            #expect(abs(scale.pitch * CGFloat(scale.count - 1) + TickScale.tick - length) < 0.001)
            #expect(abs(scale.pitch - TickScale.tick - TickScale.gap) < 0.5)
            // A dial closes: the gap after its last tick is like the others.
            let dial = TickScale(length: length, isClosed: true)
            #expect(abs(dial.pitch * CGFloat(dial.count) - length) < 0.001)
        }
    }

    @Test func onlyWholeTicksAreLit() {
        let scale = TickScale(length: 82, isClosed: false)
        #expect(scale.lit(0) == 0)
        #expect(scale.lit(1) == 1)
        // The least there is lights one tick, and almost full is not full.
        #expect(scale.lit(0.001) * 82 > TickScale.tick && scale.lit(0.001) * 82 < scale.pitch)
        #expect(scale.lit(0.999) * 82 < scale.pitch * CGFloat(scale.count - 1))
        for fraction in stride(from: 0.05, to: 1, by: 0.05) {
            let end = (scale.lit(fraction) * 82).truncatingRemainder(dividingBy: scale.pitch)
            #expect(end > TickScale.tick, "the light ends in a gap")
        }
    }

    @Test func aScaleTooShortForTicksHasNone() {
        #expect(TickScale(length: 0, isClosed: false).count == 0)
        #expect(TickScale(length: 0, isClosed: true).lit(0.5) == 0)
    }
}
