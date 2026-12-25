import Foundation
import Testing
@testable import Toolsy

@MainActor
private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting for \(what)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Samples the real Mac: the first sample comes a quarter of a second after sampling starts.
@MainActor
struct SystemMonitorTests {
    private func histories(_ monitor: SystemMonitor) -> [[Double]] {
        [monitor.cpuHistory, monitor.downloadHistory, monitor.uploadHistory, monitor.gpuHistory,
         monitor.diskReadHistory, monitor.diskWriteHistory].map(\.values)
    }

    /// A chart shows one stretch of time: what an earlier opening sampled is not drawn as if it ran on into
    /// the new samples.
    @Test func eachOpeningStartsTheChartsAfresh() async throws {
        let monitor = SystemMonitor()
        monitor.shownMetrics = monitor.availableMetrics.intersection([.cpu, .network, .gpu, .disk])
        monitor.start()
        defer { monitor.stop() }
        try await waitUntil("the first samples") { monitor.cpuHistory.values.count == 1 && monitor.downloadHistory.values.count == 1 }
        monitor.stop()
        let reading = monitor.cpu
        #expect(reading != nil)

        monitor.start()
        #expect(histories(monitor) == Array(repeating: [], count: 6))
        #expect(monitor.cpu == reading, "the last reading stays until a new one replaces it")
        try await waitUntil("a new sample") { monitor.cpuHistory.values.count == 1 }
    }

    /// A widget put back on the dashboard while the panel is open does not continue the chart it had before.
    @Test func aMetricShownAgainStartsAfresh() async throws {
        let monitor = SystemMonitor()
        monitor.shownMetrics = [.cpu, .network]
        monitor.start()
        defer { monitor.stop() }
        try await waitUntil("the first samples") { monitor.downloadHistory.values.count == 1 }
        monitor.shownMetrics = [.cpu]
        try await waitUntil("a sample without the network") { monitor.cpuHistory.values.count == 2 }
        #expect(monitor.downloadHistory.values.count == 1, "a metric that is not shown is not sampled")

        monitor.shownMetrics = [.cpu, .network]
        #expect(monitor.downloadHistory.values.isEmpty && monitor.uploadHistory.values.isEmpty)
        #expect(monitor.cpuHistory.values.count == 2, "the metrics that stayed keep their charts")
    }

    /// A page that takes the dashboard's place shows readings the dashboard may have no widget for.
    @Test func aPageHasItsOwnMetricsReadWhileItShowsThem() async throws {
        let monitor = SystemMonitor()
        monitor.shownMetrics = [.cpu]
        monitor.start()
        defer { monitor.stop() }
        try await waitUntil("the dashboard's reading") { monitor.cpu != nil }
        #expect(monitor.memory == nil)

        monitor.startShowing([.cpu, .memory])
        try await waitUntil("the page's reading") { monitor.memory != nil }
        #expect(!monitor.cpuHistory.values.isEmpty, "a metric the dashboard shows as well keeps its chart")

        // The next page appears before this one is gone, and wants the same.
        monitor.startShowing([.memory, .network])
        monitor.stopShowing([.cpu, .memory])
        try await waitUntil("the next page's reading") { !monitor.downloadHistory.values.isEmpty }
        monitor.stopShowing([.memory, .network])
        try await waitUntil("a sample for the dashboard alone") { monitor.cpuHistory.values.count >= 2 }
        let samples = monitor.downloadHistory.values.count
        let before = monitor.cpuHistory.values.count
        try await waitUntil("another one") { monitor.cpuHistory.values.count > before + 1 }
        #expect(monitor.downloadHistory.values.count <= samples + 1, "nothing shows the network any more")
    }

    @Test func uptimeIsQuantizedToWholeMinutes() {
        let monitor = SystemMonitor()
        monitor.start()
        defer { monitor.stop() }
        if let uptime = monitor.uptime {
            #expect(uptime.truncatingRemainder(dividingBy: 60) == 0)
        }
    }

    @Test func startingThenImmediatelySettingShownMetricsDoesNotWipeBaselines() async throws {
        // Direct engine interleaving: shownMetrics.didSet's begin(resetAll: false) arrives before start()'s begin(resetAll: true)
        // for the exact same generation.
        let engine = SystemSamplerEngine(batteryReader: nil, gpuReader: nil)
        _ = await engine.begin(metrics: [.cpu], generation: 1, resetAll: false)
        _ = await engine.begin(metrics: [], generation: 1, resetAll: true)
        // A load is the difference of two counters that advance every few milliseconds.
        try await Task.sleep(for: .milliseconds(100))
        let tickSnapshot = await engine.tick(shown: [.cpu], wantsInterface: false, tick: 1, generation: 1)
        #expect(tickSnapshot.cpu != nil, "a second begin(resetAll: true) in the same generation must not wipe baselines")

        // End-to-end SystemMonitor: start() followed synchronously by setting shownMetrics.
        let monitor = SystemMonitor()
        monitor.start()
        monitor.shownMetrics = [.cpu, .memory]
        defer { monitor.stop() }
        try await waitUntil("memory and cpu after immediate shownMetrics update") {
            monitor.memory != nil && monitor.cpu != nil && !monitor.cpuHistory.values.isEmpty
        }
        #expect(monitor.memory != nil)
        #expect(monitor.cpu != nil)
    }

    @Test func storageReadsAreDecoupledFromSamplerTicksAndRespectStop() async throws {
        let gate = DispatchSemaphore(value: 0)
        let expected = StorageReading(volumeName: "Test SSD", total: 500_000_000_000, available: 123_000_000_000)
        let monitor = SystemMonitor(readStorage: {
            gate.wait()
            return expected
        })
        monitor.shownMetrics = [.cpu, .storage]
        monitor.start()
        defer {
            monitor.stop()
            gate.signal()
        }

        // CPU ticks proceed without waiting for the blocked storage read.
        try await waitUntil("cpu tick while storage read is blocked") {
            !monitor.cpuHistory.values.isEmpty
        }
        #expect(monitor.storage == nil)

        // Unblocking the storage read delivers the reading asynchronously.
        gate.signal()
        try await waitUntil("storage reading arrives") {
            monitor.storage == expected
        }

        // A storage read that finishes after stop() must not overwrite state.
        let staleGate = DispatchSemaphore(value: 0)
        let stale = StorageReading(volumeName: "Stale SSD", total: 100, available: 50)
        let stoppedMonitor = SystemMonitor(readStorage: {
            staleGate.wait()
            return stale
        })
        stoppedMonitor.shownMetrics = [.storage]
        stoppedMonitor.start()
        stoppedMonitor.stop()
        staleGate.signal()
        try await Task.sleep(for: .milliseconds(100))
        #expect(stoppedMonitor.storage == nil)
    }
}
