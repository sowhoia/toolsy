import Darwin
import Foundation
import Synchronization
import Testing
@testable import Toolsy

/// Holds up the file work of a clean-up at a place that asks here, so that a test can act in the middle of it.
private nonisolated final class Gate: Sendable {
    private let state = Mutex((isClosed: false, waiting: false))

    var isWaiting: Bool { state.withLock { $0.waiting } }
    func close() { state.withLock { $0.isClosed = true } }
    func open() { state.withLock { $0.isClosed = false } }

    func pass() {
        while state.withLock({ $0.waiting = $0.isClosed; return $0.isClosed }) { usleep(1000) }
    }
}

/// What a test says the programs of this Mac are up to; may change at any time.
private nonisolated final class Programs: Sendable {
    private let use = Mutex(FileUse.nobody)

    func work(in path: String) {
        use.withLock { $0 = FileUse(of: path) }
    }

    func read(_ root: String) -> FileUse { use.withLock { $0 } }
}

@MainActor
struct CleanUpModelTests {
    private let test: CleanUpTestHome
    private let gate = Gate()
    private let programs = Programs()

    init() throws {
        test = try CleanUpTestHome()
    }

    /// A place of the test's own with an item for each folder. The work on a folder called "gated" waits at the gate.
    private func rule(_ id: String, _ section: CleanUpSection.Kind, _ preselection: CleanUpPreselection,
                      _ paths: CleanUpPath...) -> CleanUpRule {
        CleanUpRule(id: id, section: section, title: id.capitalized, cost: "Costs time.", preselection: preselection) { [gate] _ in
            paths.map { path in
                CleanUpCandidate(path: path, title: path.name, contents: .only(where: { _ in
                    if path.name == "gated" { gate.pass() }
                    return true
                }))
            }
        }
    }

    private func model(_ rules: CleanUpRule..., panel: PanelState = PanelState(),
                       _ change: (inout CleanUpModel.Environment) -> Void = { _ in }) -> CleanUpModel {
        test.model(panel: panel) {
            $0.rules = { rules }
            $0.readUse = { [programs] in programs.read($0) }
            change(&$0)
        }
    }

    private func scan(_ model: CleanUpModel) async throws {
        model.scan()
        try await test.waitUntil("the scan") { !model.isBusy }
    }

    private func result(of model: CleanUpModel) async throws -> CleanUpResult {
        try await test.waitUntil("the removal") { !model.isBusy }
        guard case .finished(let result) = model.phase else {
            Issue.record("expected a result, got \(model.phase)")
            throw CancellationError()
        }
        return result
    }

    private func item(_ name: String, in model: CleanUpModel) throws -> CleanUpItem {
        try #require(model.sections.flatMap(\.places).flatMap(\.items).first { $0.title == name })
    }

    // MARK: Looking

    @Test func nothingHappensBeforeAScan() throws {
        try test.file("a/file")
        let model = model(rule("one", .packages, .always, "a"))
        model.removeSelected()
        model.cancel()
        model.dismissResult()
        #expect(model.phase == .idle && model.sections.isEmpty && model.estimate == nil)
        #expect(test.exists("a/file"))
    }

    @Test func aScanListsWhatItFindsTheBiggestFirst() async throws {
        try test.file("small/file")
        try test.file("big/file", bytes: 1 << 20)
        try test.file("model/file", bytes: 2 << 20)
        try test.folder("empty")
        let model = model(rule("models", .models, .never, "model"), rule("none", .xcode, .always, "missing"),
                          rule("one", .packages, .always, "small", "big", "empty", "missing"))
        try await scan(model)
        #expect(model.phase == .ready && !model.isIncomplete && model.scanned != nil)
        #expect(model.sections.map(\.id) == [.packages, .models])
        let place = try #require(model.sections.first?.places.first)
        #expect(place.title == "One" && place.cost == "Costs time.")
        #expect(place.items.map(\.title) == ["big", "small"])
        #expect(place.items.map(\.size) == [1 << 20, 4096] && place.size == 1 << 20 + 4096)
        #expect(place.items.allSatisfy { $0.isPreselected && !$0.isAtLeast && !$0.isInUse && $0.activity != nil })
        #expect(model.url(of: place.items[0])?.path(percentEncoded: false) == test.path("big"))
        // Chosen is what the rule says; the model has to be chosen by the user.
        #expect(model.selectedBytes == 1 << 20 + 4096 && model.selectedCount == 2)
        let scanned = try #require(model.scanned)
        #expect(model.estimate == CleanUpEstimate(recommended: 1 << 20 + 4096, total: 3 << 20 + 4096, scanned: scanned))
        #expect(model.recentEstimate(at: scanned + CleanUpModel.shelfLife - 1) == model.estimate)
        #expect(model.recentEstimate(at: scanned + CleanUpModel.shelfLife) == nil)
    }

    @Test func aKindOrEverythingIsChosenAtOnce() async throws {
        try test.file("cache/file")
        try test.file("more/file")
        try test.file("model/file", bytes: 1 << 20)
        try test.file("used/file")
        programs.work(in: test.path("used/file"))
        let model = model(rule("one", .packages, .always, "cache", "more", "used"), rule("models", .models, .never, "model"))
        try await scan(model)
        let packages = try #require(model.sections.first { $0.id == .packages })
        let models = try #require(model.sections.first { $0.id == .models })
        #expect(model.choice == .recommended && model.selection(of: packages) == .all && model.selection(of: models) == .none)
        #expect(model.selectedBytes(in: packages) == 2 * 4096 && model.selectedBytes(in: models) == 0)
        model.setSelected(true, models)
        #expect(model.choice == .all, "what is in use cannot be chosen")
        model.setSelected(false, try item("more", in: model))
        #expect(model.choice == nil && model.selection(of: packages) == .some)
        model.choose(.none)
        #expect(model.choice == CleanUpModel.Choice.none && model.selectedCount == 0)
        model.choose(.all)
        #expect(model.selectedCount == 3)
        model.choose(.recommended)
        #expect(model.selectedCount == 2 && model.selection(of: models) == .none)
    }

    @Test func whatIsNotWorthARowIsLeftOut() async throws {
        try test.file("small/file")
        try test.file("big/file", bytes: 1 << 20)
        let model = model(rule("one", .packages, .always, "small", "big")) { $0.smallestItem = 1_000_000 }
        try await scan(model)
        #expect(model.sections.flatMap(\.places).flatMap(\.items).map(\.title) == ["big"])
    }

    @Test func eachPlaceAppearsAsSoonAsItIsKnown() async throws {
        try test.file("a/file")
        try test.file("gated/file")
        try test.file("c/file")
        let model = model(rule("one", .packages, .always, "a"), rule("two", .packages, .always, "gated"),
                          rule("three", .packages, .always, "c"))
        gate.close()
        model.scan()
        try await test.waitUntil("the second place") { gate.isWaiting && !model.sections.isEmpty }
        #expect(model.phase == .scanning(CleanUpScanProgress(done: 1, total: 3, place: "Two")))
        #expect(model.sections.flatMap(\.places).map(\.id) == ["one"])
        // The user's choice from now on, whatever comes after.
        model.setSelected(false, try item("a", in: model))
        gate.open()
        try await test.waitUntil("the scan") { !model.isBusy }
        #expect(model.sections.flatMap(\.places).map(\.id) == ["one", "two", "three"])
        #expect(Set(model.selection.map(\.path.name)) == ["gated", "c"])
    }

    /// What a scan has yet to find of a kind would be chosen again after the user had cleared the kind.
    @Test func aKindIsNotChosenAsAWholeDuringAScan() async throws {
        try test.file("a/file")
        try test.file("gated/file")
        let model = model(rule("one", .packages, .always, "a"), rule("two", .packages, .always, "gated"))
        gate.close()
        model.scan()
        try await test.waitUntil("the second place") { gate.isWaiting && !model.sections.isEmpty }
        model.setSelected(false, try #require(model.sections.first))
        #expect(model.selectedCount == 1)
        gate.open()
        try await test.waitUntil("the scan") { !model.isBusy }
        model.setSelected(false, try #require(model.sections.first))
        #expect(model.selectedCount == 0)
    }

    @Test func aStoppedScanKeepsWhatItHasFound() async throws {
        try test.file("a/file")
        try test.file("gated/file")
        try test.file("c/file")
        let model = model(rule("one", .packages, .always, "a"), rule("two", .packages, .always, "gated"),
                          rule("three", .packages, .always, "c"))
        gate.close()
        model.scan()
        try await test.waitUntil("the second place") { gate.isWaiting }
        model.cancel()
        gate.open()
        try await test.waitUntil("the end") { !model.isBusy }
        #expect(model.phase == .ready && model.isIncomplete)
        // Nothing half measured.
        #expect(model.sections.flatMap(\.places).map(\.id) == ["one"])
        #expect(model.estimate?.total == 4096)
    }

    @Test func aScanStoppedBeforeItFoundAnythingWasNone() async throws {
        try test.file("gated/file")
        let model = model(rule("one", .packages, .always, "gated"))
        gate.close()
        model.scan()
        try await test.waitUntil("the place") { gate.isWaiting }
        model.cancel()
        gate.open()
        try await test.waitUntil("the end") { !model.isBusy }
        #expect(model.phase == .idle && model.estimate == nil)
    }

    @Test func closingThePanelStopsAScan() async throws {
        try test.file("gated/file")
        try test.file("c/file")
        let panel = PanelState()
        panel.setVisible(true)
        let model = model(rule("one", .packages, .always, "gated"), rule("two", .packages, .always, "c"), panel: panel)
        gate.close()
        model.scan()
        try await test.waitUntil("the place") { gate.isWaiting }
        panel.setVisible(false)
        gate.open()
        try await test.waitUntil("the end") { !model.isBusy }
        #expect(model.phase == .idle && model.sections.isEmpty)
    }

    @Test func aNewScanForgetsTheOldOne() async throws {
        try test.file("a/file")
        try test.file("b/file")
        let model = model(rule("one", .packages, .always, "a", "b"))
        try await scan(model)
        let old = try item("a", in: model)
        try FileManager.default.removeItem(atPath: test.path("a"))
        try await scan(model)
        #expect(model.sections.flatMap(\.places).flatMap(\.items).map(\.title) == ["b"])
        // The page may still hold the old item for a moment.
        model.setSelected(true, old)
        #expect(!model.isSelected(old) && model.selectedCount == 1)
    }

    @Test func withoutAHomeFolderAScanFails() async throws {
        let model = CleanUpModel(home: nil, panel: PanelState())
        model.scan()
        guard case .failed = model.phase else {
            Issue.record("expected a failure, got \(model.phase)")
            return
        }
        #expect(model.estimate == nil)
        model.dismissResult()
        #expect(model.phase == .idle)
    }

    // MARK: Choosing

    @Test func whatIsInUseCannotBeChosen() async throws {
        try test.file("a/file")
        try test.file("b/file")
        programs.work(in: test.path("a/file"))
        let model = model(rule("one", .packages, .always, "a", "b"))
        try await scan(model)
        let used = try item("a", in: model), free = try item("b", in: model)
        #expect(used.users == ["node"] && used.isInUse && !free.isInUse)
        #expect(!model.isSelected(used) && model.isSelected(free))
        model.setSelected(true, used)
        #expect(!model.isSelected(used))
        let place = try #require(model.sections.first?.places.first)
        #expect(model.selection(of: place) == .all)
        model.setSelected(false, place)
        #expect(model.selection(of: place) == .none)
        model.setSelected(true, place)
        #expect(model.selection.map(\.path) == ["b"])
        #expect(model.estimate?.total == 4096)
    }

    @Test func aPlaceIsChosenAsAWholeOrInPart() async throws {
        for name in ["a", "b", "c"] { try test.file("\(name)/file") }
        let model = model(rule("one", .packages, .never, "a", "b", "c"))
        try await scan(model)
        let place = try #require(model.sections.first?.places.first)
        #expect(model.selection(of: place) == .none && model.selectedBytes == 0)
        model.setSelected(true, try item("b", in: model))
        #expect(model.selection(of: place) == .some && model.selectedBytes == 4096)
        model.setSelected(true, place)
        #expect(model.selection(of: place) == .all && model.selectedBytes == 3 * 4096 && model.selectedCount == 3)
    }

    // MARK: Removing

    @Test func aRemovalTellsWhatIsGoneAndWhatTheDiskHasGained() async throws {
        try test.file("a/file", bytes: 1 << 20)
        try test.file("b/file")
        try test.file("c/file")
        let free = Mutex<[Int64]>([100 << 20, 101 << 20])
        let model = model(rule("one", .packages, .always, "a", "b"), rule("two", .models, .never, "c")) {
            $0.readSpace = { _ in VolumeSpace(free: free.withLock { $0.removeFirst() }, snapshots: 0) }
        }
        try await scan(model)
        model.removeSelected()
        #expect(model.isRemoving && model.isBusy)
        let result = try await result(of: model)
        #expect(result.removedItems == 2 && result.removedBytes == 1 << 20 + 4096)
        #expect(result.freeBefore == 100 << 20 && result.freeAfter == 101 << 20 && result.gained == 1 << 20)
        #expect(result.skipped.isEmpty && !result.wasStopped && result.explanation == nil)
        #expect(try test.files() == ["c/file"])
        // What is gone is no longer listed; the rest can still be chosen, after the result was read.
        #expect(model.sections.flatMap(\.places).flatMap(\.items).map(\.title) == ["c"])
        #expect(model.selection.isEmpty && model.estimate?.recommended == 0 && model.estimate?.total == 4096)
        model.setSelected(true, try item("c", in: model))
        #expect(model.selection.isEmpty)
        model.dismissResult()
        #expect(model.phase == .ready)
        model.setSelected(true, try item("c", in: model))
        #expect(model.selectedCount == 1)
    }

    @Test func aStoppedRemovalEndsAfterTheItemItIsAt() async throws {
        try test.file("gated/file", bytes: 1 << 20)
        try test.file("b/file")
        let model = model(rule("one", .packages, .always, "gated", "b"))
        try await scan(model)
        gate.close()
        model.removeSelected()
        try await test.waitUntil("the first item") { gate.isWaiting }
        #expect(model.phase == .removing(CleanUpRemovalProgress(total: 2, item: "gated")))
        // The choice is settled.
        model.setSelected(false, try item("b", in: model))
        model.scan()
        #expect(model.selectedCount == 2 && model.isRemoving)
        model.cancel()
        #expect(model.phase == .removing(CleanUpRemovalProgress(total: 2, item: "gated", isStopping: true)))
        gate.open()
        let result = try await result(of: model)
        #expect(result.wasStopped && result.removedItems == 1 && result.skipped.isEmpty)
        #expect(try test.files() == ["b/file"])
        #expect(model.selection.map(\.path) == ["b"])
    }

    @Test func closingThePanelLetsARemovalGoOn() async throws {
        try test.file("gated/file", bytes: 1 << 20)
        try test.file("b/file")
        let panel = PanelState()
        panel.setVisible(true)
        let model = model(rule("one", .packages, .always, "gated", "b"), panel: panel)
        try await scan(model)
        gate.close()
        model.removeSelected()
        try await test.waitUntil("the first item") { gate.isWaiting }
        panel.setVisible(false)
        gate.open()
        let result = try await result(of: model)
        #expect(!result.wasStopped && result.removedItems == 2)
        #expect(try test.files() == [])
    }

    /// With a real program and the kernel's own word: it names the file by where it was put aside.
    @Test func whatWasTakenIntoUseSinceTheScanIsSkipped() async throws {
        try test.file("a/file")
        try test.file("b/file")
        let model = model(rule("one", .packages, .always, "a", "b")) { $0.readUse = { FileUse.read(below: $0) } }
        try await scan(model)
        let used = try item("a", in: model)
        let program = try CleanUpTestHome.program(reading: test.path("a/file"))
        defer { program.terminate() }
        // What the scan knew about the programs may still be remembered, but not for the last look before the deletion.
        model.removeSelected()
        let result = try await result(of: model)
        #expect(result.removedItems == 1)
        #expect(result.skipped == [CleanUpResult.Skipped(id: used.id, title: "a", reason: .inUse(["sleep"]))])
        #expect(try test.files() == ["a/file"])
        #expect(try item("a", in: model).users == ["sleep"] && model.selection.isEmpty)
    }

    @Test func whatWasReplacedSinceTheScanIsSkippedAndNoLongerListed() async throws {
        try test.file("a/file")
        let model = model(rule("one", .packages, .always, "a"))
        try await scan(model)
        try FileManager.default.moveItem(atPath: test.path("a"), toPath: test.outside + "/a")
        try test.link("a", to: test.outside + "/a")
        model.removeSelected()
        let result = try await result(of: model)
        #expect(result.skipped.map(\.reason) == [.changed] && result.removedItems == 0 && result.removedBytes == 0)
        #expect(test.exists(test.outside + "/a/file"))
        #expect(model.sections.isEmpty)
    }

    @Test func whatIsLeftOfAnItemIsMeasuredAgain() async throws {
        try test.file("a/file", bytes: 1 << 20)
        try test.file("a/closed/file")
        chmod(test.path("a/closed"), 0o555)
        let model = model(rule("one", .packages, .always, "a"))
        try await scan(model)
        model.removeSelected()
        let result = try await result(of: model)
        #expect(result.removedBytes == 1 << 20 && result.removedItems == 0)
        #expect(result.skipped.map(\.reason) == [.filesLeft(1)])
        #expect(try item("a", in: model).size == 4096 && model.selection.isEmpty)
    }

    // MARK: The truth about the space

    private func freeAfter(_ readings: [VolumeSpace]) async throws -> (free: Int64?, looks: Int) {
        try test.file("a/file", bytes: 10 << 20)
        let remaining = Mutex(readings)
        let model = model(rule("one", .packages, .always, "a")) {
            $0.readSpace = { _ in remaining.withLock { $0.count > 1 ? $0.removeFirst() : $0.first } }
        }
        try await scan(model)
        model.removeSelected()
        let result = try await result(of: model)
        return (result.freeAfter, readings.count - remaining.withLock { $0.count })
    }

    @Test func theDiskGetsAFewSecondsToGiveTheSpaceBack() async throws {
        let before = VolumeSpace(free: 100 << 20, snapshots: 0), after = VolumeSpace(free: 110 << 20, snapshots: 0)
        #expect(try await freeAfter([before, before, before, after, before]) == (110 << 20, 4))
        // Not for ever.
        #expect(try await freeAfter(Array(repeating: before, count: 20)) == (100 << 20, 6))
        // And not when a snapshot holds the files, for hours.
        let held = VolumeSpace(free: 100 << 20, snapshots: 2)
        #expect(try await freeAfter([held, held, held, after]) == (100 << 20, 2))
    }

    /// The kernel lists snapshots for the volume's topmost folder only.
    @Test func theSpaceIsReadFromTheVolumeTheHomeFolderIsOn() throws {
        let space = try #require(VolumeSpace.read(test.home))
        var volume = statfs()
        try #require(statfs(test.home.path, &volume) == 0)
        #expect(space.free > 0 && space.free < Int64(volume.f_blocks) * Int64(volume.f_bsize))
        #expect(space.snapshots != nil)
        #expect(test.home.path.hasPrefix(volume.mountPoint) || volume.mountPoint == "/System/Volumes/Data")
    }

    @Test func aResultExplainsItselfWhenTheDiskSaysOtherwise() {
        func explanation(removed: Int64, gained: Int64?, snapshots: Int? = 0) -> String? {
            CleanUpResult(removedBytes: removed, freeBefore: 0, freeAfter: gained, snapshots: snapshots).explanation
        }
        let gigabyte: Int64 = 1_000_000_000
        #expect(explanation(removed: 10 * gigabyte, gained: 10 * gigabyte) == nil)
        #expect(explanation(removed: 10 * gigabyte, gained: 9 * gigabyte) == nil)
        #expect(explanation(removed: 10 * gigabyte, gained: nil) == nil)
        // Other programs always write a little.
        #expect(explanation(removed: gigabyte / 10, gained: -gigabyte / 20) == nil)
        #expect(explanation(removed: 0, gained: -5 * gigabyte) == nil)
        let held = explanation(removed: 10 * gigabyte, gained: 0, snapshots: 24)
        let used = explanation(removed: 10 * gigabyte, gained: 5 * gigabyte)
        let more = explanation(removed: gigabyte, gained: 5 * gigabyte, snapshots: 24)
        #expect(held?.contains("24") == true)
        #expect(used != nil && used != held && more != nil && more != used && more != held)
        #expect(explanation(removed: 10 * gigabyte, gained: 0, snapshots: nil) == used)
    }
}
