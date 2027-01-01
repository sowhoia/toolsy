import AppKit
import Testing
@testable import Toolsy

@MainActor
struct MenuBarTests {
    @Test func selectionsKeepTheirOrderIgnoreDuplicatesAndSurviveRelaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        try ToolFile.write(Data(#"{"version":1,"alerts":["heat"],"menuMetrics":["battery","future","battery"]}"#.utf8), to: file)
        let settings = AppSettings(file: file)
        #expect(settings.menuMetrics == [.battery] && !settings.hidesMenuIcon)
        settings.set(.memory, shown: true)
        settings.set(.cpu, shown: true)
        settings.set(.memory, shown: true)
        settings.set(.battery, shown: false)
        settings.set(.battery, shown: true)
        settings.hidesMenuIcon = true
        let restored = AppSettings(file: file)
        #expect(restored.menuMetrics == [.memory, .cpu, .battery] && restored.hidesMenuIcon)
        #expect(restored.alerts == [.heat] && restored.saveError == nil)
    }

    @Test func noSamplingWithoutMetricsOrDuringDisplaySleep() async throws {
        let metrics = MenuBarMetrics(hasBattery: false, isSimulated: true)
        let center = NotificationCenter()
        metrics.observeSleep(in: center)
        metrics.show([.battery])
        #expect(metrics.readings.isEmpty && !metrics.isSampling)
        metrics.show([.network, .cpu, .battery])
        #expect(metrics.isSampling && metrics.readings.map(\.symbol) == ["arrow.up.arrow.down", "cpu"])
        for _ in 0..<100 where metrics.readings.first?.isOn != true { await Task.yield() }
        #expect(metrics.readings.last?.value == Format.percent(0.24))
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(!metrics.isSampling)
        metrics.show([.memory])
        #expect(!metrics.isSampling)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(metrics.isSampling)
        metrics.show([])
        #expect(!metrics.isSampling && metrics.readings.isEmpty)
    }

    @Test func templateDoesNotChangeWidthOrLoseItsLastIcon() {
        let empty = MenuBarImage.make([])
        #expect(empty.size.width > 0 && MenuBarImage.make([], hideIcon: true).size == empty.size)
        let samples = [MenuSample(), MenuSample(cpu: 0.03, memory: 0.1, bytesPerSecond: 5, battery: 4),
                       MenuSample(cpu: 1, memory: 1, bytesPerSecond: 123_456_789, battery: 100)]
        let images = samples.map { sample in MenuBarImage.make(MenuMetric.allCases.map { $0.reading(sample) }) }
        #expect(images.allSatisfy { $0.isTemplate && $0.size == images[0].size })
        let hidden = MenuBarImage.make(MenuMetric.allCases.map { $0.reading(samples[1]) }, hideIcon: true)
        #expect(hidden.size.width < images[0].size.width && hidden.size.width > 0)
    }
}
