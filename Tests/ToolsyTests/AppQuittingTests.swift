import Foundation
import Testing
@testable import Toolsy

private let gigabyte: UInt64 = 1 << 30

/// Apps on a made-up Mac, whose memory use is read as the test says it goes.
@MainActor
private final class Desk {
    let mac = MadeUpMac()
    let control: ProcessControl
    let clock = ManualClock()
    /// What memory use is read as, one reading after the other; the last one stays.
    var used: [UInt64?]
    private(set) lazy var quitting = AppQuitting(readMemory: { [unowned self] in readMemory() }, clock: clock)

    init(used: [UInt64?] = [10 * gigabyte, 8 * gigabyte]) {
        self.used = used
        let folder = FileManager.default.temporaryDirectory.appending(path: "ToolsyTests-\(UUID().uuidString)")
        control = ProcessControl(dataRoot: folder, calls: mac)
    }

    private func readMemory() -> MemoryReading? {
        let next = used.count > 1 ? used.removeFirst() : used[0]
        return next.map {
            MemoryReading(used: $0, total: 16 * gigabyte, app: 0, wired: 0, compressed: 0, cachedFiles: 0, free: 0, swapUsed: 0,
                          pressure: .normal)
        }
    }

    /// Opens an app, which quits when it is asked unless `declines`.
    func open(_ name: String, pid: pid_t, declines: Bool = false, onRequest: @escaping () -> Void = {}) -> ProcessGroup {
        mac.start(pid, name)
        let app = MadeUpMac.App()
        app.onRequest = { [unowned self] _ in
            onRequest()
            if !declines { mac.end(pid) }
        }
        mac.applications[name] = app
        return mac.group(name, pid, role: .app, application: pid)
    }

    func requests(to name: String) -> [MadeUpMac.App.Request] { mac.applications[name]?.requests ?? [] }

    /// Quits the apps and lets memory settle.
    func quit(_ apps: [ProcessGroup]) async {
        quitting.quit(apps, through: control)
        while quitting.work != nil {
            if clock.sleeping > 0 { clock.advance(by: MemoryOptimizer.settleTime) }
            await Task.yield()
        }
    }

    var result: AppQuitting.Result? {
        if case .finished(let result) = quitting.phase { result } else { nil }
    }
}

struct AppQuittingTests {
    @Test func theAppsAreAskedOneAfterTheOther() async {
        let desk = Desk()
        var phases: [AppQuitting.Phase] = []
        let apps = [("Mail", 100), ("Notes", 200)].map { name, pid in
            desk.open(name, pid: pid_t(pid)) { phases.append(desk.quitting.phase) }
        }
        #expect(!desk.quitting.isBusy)
        await desk.quit(apps)
        #expect(phases == [.quitting("Mail", number: 1, count: 2), .quitting("Notes", number: 2, count: 2)])
        #expect(desk.requests(to: "Mail") == [.quit])
        #expect(desk.requests(to: "Notes") == [.quit])
    }

    @Test func itTellsHowFarMemoryUseFell() async throws {
        let desk = Desk()
        await desk.quit([desk.open("Mail", pid: 100), desk.open("Notes", pid: 200)])
        let result = try #require(desk.result)
        #expect(result == .init(quit: ["Mail", "Notes"], stillOpen: [], usedBefore: 10 * gigabyte, usedAfter: 8 * gigabyte))
        #expect(result.freed == 2 * gigabyte)
        #expect(desk.quitting.pending.isEmpty)
        #expect(!desk.quitting.isBusy)
    }

    /// Other apps may have taken more meanwhile.
    @Test func aRiseIsNoFall() {
        #expect(AppQuitting.Result(quit: [], stillOpen: [], usedBefore: gigabyte, usedAfter: 2 * gigabyte).freed == 0)
        #expect(AppQuitting.Result(quit: [], stillOpen: [], usedBefore: nil, usedAfter: gigabyte).freed == 0)
    }

    @Test func anAppThatAsksAboutADocumentIsStillOpenAndTheNextIsAskedAllTheSame() async throws {
        let desk = Desk()
        await desk.quit([desk.open("Pages", pid: 100, declines: true), desk.open("Notes", pid: 200)])
        let result = try #require(desk.result)
        #expect(result.stillOpen == ["Pages"])
        #expect(result.quit == ["Notes"])
        #expect(desk.requests(to: "Pages") == [.quit], "asked, not forced")
        #expect(desk.mac.waits == [AppQuitting.patience, AppQuitting.patience])
    }

    @Test func onceTheUserHasAnsweredItItIsNoLongerCalledOpen() async throws {
        let desk = Desk(used: [10 * gigabyte, 9 * gigabyte, 7 * gigabyte])
        await desk.quit([desk.open("Pages", pid: 100, declines: true), desk.open("Notes", pid: 200)])
        desk.quitting.refresh(through: desk.control)
        #expect(desk.result?.stillOpen == ["Pages"])
        desk.mac.end(100)
        desk.quitting.refresh(through: desk.control)
        #expect(desk.result == .init(quit: ["Pages", "Notes"], stillOpen: [], usedBefore: 10 * gigabyte, usedAfter: 7 * gigabyte))
    }

    @Test func anAppThatHasQuitByItselfIsNotWaitedFor() async {
        let desk = Desk()
        let app = desk.open("Mail", pid: 100)
        desk.mac.end(100)
        desk.mac.applications = [:]
        await desk.quit([app])
        #expect(desk.result?.quit == ["Mail"])
        #expect(desk.mac.waits.isEmpty)
    }

    @Test func anAppThatCannotBeAskedIsSaidToBeOpen() async {
        let desk = Desk()
        let app = desk.open("Mail", pid: 100)
        desk.mac.applications = [:]
        await desk.quit([app])
        #expect(desk.result?.stillOpen == ["Mail"])
    }

    /// What has quit leaves the page at once. A process that got its pid is another one.
    @Test func whatHasQuitIsKnownByItsProcess() async throws {
        let desk = Desk()
        let app = desk.open("Mail", pid: 100)
        let key = try #require(app.applicationKey)
        desk.mac.applications["Mail"]?.onRequest = { _ in
            desk.mac.end(100)
            desk.mac.start(100, "other")
        }
        await desk.quit([app])
        #expect(desk.result?.quit == ["Mail"])
        #expect(desk.quitting.ended == [key])
    }

    @Test func appsPickedMeanwhileAreAskedToo() async {
        let desk = Desk()
        let notes = desk.open("Notes", pid: 200)
        var mail: ProcessGroup?
        mail = desk.open("Mail", pid: 100) {
            // The second click on an app that is quitting already changes nothing.
            desk.quitting.quit([mail, notes].compactMap(\.self), through: desk.control)
        }
        await desk.quit([mail].compactMap(\.self))
        #expect(desk.result?.quit == ["Mail", "Notes"])
        #expect(desk.requests(to: "Mail") == [.quit])
        #expect(desk.requests(to: "Notes") == [.quit])
    }

    @Test func theResultLeavesAfterAWhile() async throws {
        let desk = Desk()
        await desk.quit([desk.open("Mail", pid: 100)])
        for _ in 0..<20 { await Task.yield() }
        #expect(desk.clock.sleeping == 0, "its time begins when the page has it on screen")
        desk.quitting.refresh(through: desk.control)
        while desk.clock.sleeping == 0 { await Task.yield() }
        desk.clock.advance(by: MemoryOptimizer.resultLifetime - .milliseconds(1))
        for _ in 0..<20 { await Task.yield() }
        #expect(desk.result != nil)
        desk.clock.advance(by: .milliseconds(1))
        let deadline = ContinuousClock.now + .seconds(10)
        while desk.quitting.phase != .idle, ContinuousClock.now < deadline { await Task.yield() }
        #expect(desk.quitting.phase == .idle)
    }

    @Test func theResultCanBeDismissed() async {
        let desk = Desk()
        await desk.quit([desk.open("Mail", pid: 100)])
        desk.quitting.dismissResult()
        #expect(desk.quitting.phase == .idle)
    }
}

struct QuittingMessageTests {
    private let total = 16 * gigabyte

    private func message(quit: [String] = ["Mail"], stillOpen: [String] = [], from before: UInt64? = 10 * gigabyte,
                         to after: UInt64? = 8 * gigabyte) -> OptimizationMessage? {
        OptimizationMessage(quitting: .finished(.init(quit: quit, stillOpen: stillOpen, usedBefore: before, usedAfter: after)),
                            total: total)
    }

    @Test func whileItWorksItNamesTheApp() {
        #expect(OptimizationMessage(quitting: .idle, total: total) == nil)
        let one = OptimizationMessage(quitting: .quitting("Mail", number: 1, count: 1), total: total)
        #expect(one?.title == "Quitting “Mail”…" && one?.detail == nil && one?.tone == .working)
        let second = OptimizationMessage(quitting: .quitting("Notes", number: 2, count: 3), total: total)
        #expect(second?.detail == "2 of 3")
        #expect(OptimizationMessage(quitting: .measuring, total: total)?.title == "Measuring memory use…")
    }

    @Test func theFallIsTheHeadline() {
        #expect(message()?.tone == .freed)
        #expect(message()?.title == "2 GB freed")
        #expect(message()?.detail == "Memory used: 10 GB → 8 GB")
        // Not one has quit, so it was somebody else's memory.
        #expect(message(quit: [], stillOpen: ["Mail"])?.detail?.contains("freed") == false)
    }

    /// Memory use goes up and down by itself: less than that is not called freed.
    @Test func aFallWithinTheNoiseIsNotCalledFreed() {
        let noise = message(to: 10 * gigabyte - OptimizationMessage.noticeable(total: total) + 1)
        #expect(noise?.tone == .nothingFreed)
        #expect(noise?.title == "Quit, but memory use is about the same")
    }

    @Test func whatIsStillOpenComesFirst() throws {
        let some = try #require(message(stillOpen: ["Pages"]))
        #expect(some.tone == .partial)
        #expect(some.title == "Still open: Pages")
        #expect(some.detail?.components(separatedBy: "\n").suffix(2) == ["2 GB freed", "Memory used: 10 GB → 8 GB"])
        let none = try #require(message(quit: [], stillOpen: ["Pages"], to: 10 * gigabyte))
        #expect(none.detail == "An app may ask about unsaved changes first, or take a while to quit.",
                "nothing quit, nothing to measure")
    }

    @Test func aReadingThatFailedIsAdmitted() {
        #expect(message(to: nil)?.detail == "Toolsy couldn’t read the memory usage.")
    }
}
