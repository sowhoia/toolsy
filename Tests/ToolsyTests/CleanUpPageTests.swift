import Foundation
import Testing
@testable import Toolsy

private let megabyte: Int64 = 1_000_000

/// An item of 10 MB that costs what its place costs, unless told otherwise.
private func item(_ title: String, in place: String = "place", size: Int64 = 10 * megabyte, cost: String = "Comes back.",
                  detail: String? = nil, isAtLeast: Bool = false, activity: CleanUpActivity? = nil,
                  isPreselected: Bool = true, users: [String] = [], appPath: String? = nil) -> CleanUpItem {
    CleanUpItem(id: CleanUpItem.ID(place: place, path: CleanUpPath(stringLiteral: "Library/Caches/\(title)")), title: title,
                detail: detail, cost: cost, size: size, isAtLeast: isAtLeast, activity: activity,
                isPreselected: isPreselected, users: users, appPath: appPath)
}

/// A place of that size with one item of the same name.
private func place(_ title: String, size: Int64 = 10 * megabyte, cost: String = "Comes back.",
                   isPreselected: Bool = true) -> CleanUpPlace {
    CleanUpPlace(id: title, title: title, cost: cost,
                 items: [item(title, in: title, size: size, cost: cost, isPreselected: isPreselected)])
}

private func place(_ title: String, _ items: [CleanUpItem]) -> CleanUpPlace {
    CleanUpPlace(id: title, title: title, cost: "Comes back.", items: items)
}

struct CleanUpStageTests {
    private func stage(_ phase: CleanUpModel.Phase, hasPlaces: Bool = false, wasStopped: Bool = false) -> CleanUpStage {
        CleanUpStage(phase, hasPlaces: hasPlaces, wasStopped: wasStopped)
    }

    @Test func aScanShowsWhatItFindsAsItGoesAndNothingFoundOnlyWhenItIsOver() {
        // The moment before the scan starts looks like the scan.
        #expect(stage(.idle) == .looking)
        #expect(stage(.scanning(CleanUpScanProgress())) == .looking)
        #expect(stage(.scanning(CleanUpScanProgress()), hasPlaces: true) == .list)
        #expect(stage(.ready, hasPlaces: true) == .list)
        #expect(stage(.ready) == .nothingFound)
        #expect(stage(.idle, wasStopped: true) == .stopped)
    }

    /// The list stays out of sight until the user has read what came of it, though it is still known.
    @Test func aRemovalAndItsResultTakeThePlaceOfTheList() {
        let result = CleanUpResult(removedBytes: 1)
        #expect(stage(.removing(CleanUpRemovalProgress(total: 1)), hasPlaces: true) == .removing)
        #expect(stage(.finished(result), hasPlaces: true) == .finished(result))
        #expect(stage(.failed("No")) == .failed("No"))
    }

    @Test func thePageScansWhenNoScanHasGotThrough() {
        func starts(_ phase: CleanUpModel.Phase, isIncomplete: Bool = false, isOutdated: Bool = false,
                    wasStopped: Bool = false) -> Bool {
            CleanUpModel.startsScan(in: phase, isIncomplete: isIncomplete, isOutdated: isOutdated, wasStopped: wasStopped)
        }
        #expect(starts(.idle))
        #expect(starts(.failed("No")))
        // The panel was closed in the middle of it.
        #expect(starts(.ready, isIncomplete: true))
        #expect(starts(.ready, isOutdated: true))
        #expect(!starts(.ready))
        #expect(!starts(.scanning(CleanUpScanProgress())))
        #expect(!starts(.removing(CleanUpRemovalProgress(total: 1))))
        #expect(!starts(.finished(CleanUpResult()), isIncomplete: true))
        // Whoever stops a scan does not want the next one at once.
        #expect(!starts(.ready, isIncomplete: true, wasStopped: true))
        #expect(!starts(.idle, wasStopped: true))
    }
}

struct CleanUpOrderTests {
    @Test func theBiggestPlaceComesFirst() {
        let places = [place("npm", size: 2 * megabyte), place("Yarn", size: 9 * megabyte), place("Bun", size: 2 * megabyte)]
        #expect(CleanUpOrder.arranged(places).map(\.title) == ["Yarn", "Bun", "npm"])
    }

    @Test func whileTheUserIsAtTheListNothingMovesAndWhatIsNewComesBelow() {
        let shown = ["npm", "Bun"]
        let found = [place("npm", size: megabyte), place("Yarn", size: 9 * megabyte), place("Bun", size: 2 * megabyte),
                     place("pip", size: 50 * megabyte)]
        #expect(CleanUpOrder.arranged(found, keeping: shown).map(\.title) == ["npm", "Bun", "Yarn", "pip"])
        // Places that are gone leave no trace.
        #expect(CleanUpOrder.arranged([found[1], found[2]], keeping: shown).map(\.title) == ["Bun", "Yarn"])
    }

    @Test func aPlaceUnfoldsWhenThereIsMoreToSee() {
        #expect(!place("npm").unfolds)
        #expect(place("Caches of apps", [item("Example")]).unfolds)
        #expect(place("Projects", [item("One"), item("Two")]).unfolds)
    }

    @Test func aLongPlaceShowsItsBiggestItemsUntilAskedForAll() {
        func shown(of count: Int, all: Bool = false) -> Int {
            place("Projects", (0..<count).map { item("Project \($0)") }).shownItems(all: all).count
        }
        #expect(shown(of: 3) == 3)
        // A button for one or two more rows would take their room.
        #expect(shown(of: 10) == 10)
        #expect(shown(of: 11) == 8)
        #expect(shown(of: 300) == 8)
        #expect(shown(of: 300, all: true) == 300)
    }
}

struct CleanUpResultsTests {
    @Test func wordsMatchTheSameItemAcrossItsNamePlaceAppAndFolder() {
        let app = item("Café", detail: "org.example.Editor", appPath: "/Applications/Writer.app")
        let others = (1...12).map { item("Other \($0)") }
        let apps = CleanUpSection(id: .apps, places: [place("Caches of apps", others + [app])])
        let logs = CleanUpSection(id: .logs, places: [place("Logs", [item("Writer.log")])])
        func search(_ query: String, group: CleanUpSection.Kind? = nil) -> CleanUpResults {
            CleanUpResults([apps, logs], query: query, group: group)
        }
        let match = search("  CAFE    apps editor  ~/library/Caches writer.app ")
        #expect(match.visible.map(\.id) == [.apps])
        #expect(match.visible.first?.places.first?.items == [app])
        #expect(match.count == 1 && match.total == 14 && match.visible.first?.size == app.size)
        #expect(search("Other editor").visible.isEmpty)
        #expect(search("writer").count == 2)
        #expect(search("writer", group: .logs).visible == [logs])
        let elsewhere = search("editor", group: .logs)
        #expect(elsewhere.visible.isEmpty && elsewhere.groups.first?.places.first?.items == [app])
        let cleared = search(" \t ")
        #expect(!cleared.isSearching && cleared.visible == [apps, logs])
    }

    @Test func choicesOnlyAffectVisibleMatchesAndHiddenSelectionsAreExplicit() async throws {
        let home = try CleanUpTestHome()
        try home.file(".npm/_cacache/content")
        try home.file("Library/Caches/pip/http")
        try home.file("Library/Caches/Example/file")
        try home.file("Library/Caches/Elsewhere/file")
        let busy = try home.file("Library/Caches/ExampleBusy/file")
        let model = home.model { $0.readUse = { _ in FileUse(of: busy) } }
        model.scan()
        try await home.waitUntil("the scan") { !model.isBusy }
        let results = CleanUpResults(model.sections, query: "Library/Caches", group: nil)
        #expect(results.count == 4 && results.total == 5)
        #expect(results.hiddenSelection(in: model).map(\.path.name) == ["_cacache"])
        #expect(results.choice(in: model) == .recommended)
        results.choose(.none, in: model)
        #expect(model.selection.map(\.path.name) == ["_cacache"])
        results.choose(.all, in: model)
        #expect(results.choice(in: model) == .all)
        #expect(Set(model.selection.map(\.path.name)) == ["_cacache", "pip", "Example", "Elsewhere"])
        results.choose(.recommended, in: model)
        #expect(Set(model.selection.map(\.path.name)) == ["_cacache", "pip"])

        let apps = CleanUpResults(model.sections, query: "example", group: .apps)
        let section = try #require(apps.visible.first)
        let place = try #require(section.places.first)
        #expect(place.items.filter(\.isInUse).map(\.title) == ["ExampleBusy"])
        model.setSelected(true, section)
        #expect(Set(model.selection.map(\.path.name)) == ["_cacache", "pip", "Example"])
        model.setSelected(false, place)
        #expect(model.selection.count == 2 && apps.hiddenSelection(in: model) == model.selection)
        apps.choose(.all, in: model)
        #expect(apps.hiddenSelection(in: model).count == 2)
        let packages = CleanUpResults(model.sections, query: "", group: .packages)
        packages.choose(.none, in: model)
        #expect(model.selection.map(\.path.name) == ["Example"])
        #expect(packages.hiddenSelection(in: model) == model.selection)
        packages.choose(.all, in: model)
        let all = CleanUpResults(model.sections, query: "", group: nil)
        #expect(all.hiddenSelection(in: model).isEmpty && model.selectedCount == 3)
        apps.deselectHidden(in: model)
        #expect(apps.hiddenSelection(in: model).isEmpty)
        #expect(model.chosenPlaces.flatMap(\.items).map(\.title) == ["Example"])
        let empty = CleanUpResults(model.sections, query: "no matches", group: nil)
        empty.choose(.all, in: model)
        #expect(empty.hiddenSelection(in: model) == model.selection && model.selectedCount == 1)
    }
}

struct CleanUpRowTextTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 86_400

    @Test func aSizeThatCouldNotBeMeasuredEntirelySaysSo() {
        let size = Format.storage(5 * megabyte)
        #expect(CleanUpAmount(5 * megabyte) == CleanUpAmount(5 * megabyte, isAtLeast: false))
        #expect(CleanUpAmount(5 * megabyte).text == size)
        #expect(CleanUpAmount(5 * megabyte, isAtLeast: true).text == "≥ " + size)
        #expect(CleanUpAmount(5 * megabyte, isAtLeast: true).spoken == "at least " + size)
    }

    @Test func workspaceTotalsOnlyCountUnreadablePartsOfIncludedItems() {
        let free = item("Free")
        let partial = item("Partial", size: 5 * megabyte, isAtLeast: true)
        let busy = item("Busy", size: 7 * megabyte, isAtLeast: true, users: ["node"])
        let places = [place("Caches", [free, busy]), place("Builds", [partial])]
        #expect(CleanUpAmount(in: places) == CleanUpAmount(22 * megabyte, isAtLeast: true))
        #expect(CleanUpAmount(in: places) { !$0.isInUse } == CleanUpAmount(15 * megabyte, isAtLeast: true))
        #expect(CleanUpAmount(in: places) { $0.id == free.id } == CleanUpAmount(10 * megabyte))
        #expect(CleanUpAmount(in: places) { _ in false } == CleanUpAmount(0))
    }

    @Test func theScaleAndSelectionExcludeBusyFilesAndKeepTheirLowerBounds() {
        let busy = item("Busy", users: ["Editor"])
        let partial = item("Partial", isAtLeast: true)
        let free = item("Free")
        let sections = [
            CleanUpSection(id: .packages, places: [place("Builds", [free, busy, partial])]),
            CleanUpSection(id: .apps, places: [place("Caches", [item("Cache", size: megabyte)])]),
        ]
        let sizes = CleanUpBreakdown(sections, selection: [free.id, busy.id])
        #expect(sizes.available == CleanUpAmount(21 * megabyte, isAtLeast: true))
        #expect(sizes.selected == CleanUpAmount(10 * megabyte))
        #expect(sizes.parts == [.init(available: 20 * megabyte, selected: 10 * megabyte), .init(available: megabyte)])
        let more = CleanUpBreakdown(sections, selection: [free.id, partial.id])
        #expect(more.selected == CleanUpAmount(20 * megabyte, isAtLeast: true))
        #expect(more.selectedBytes == 20 * megabyte)
        #expect(CleanUpBreakdown(sections, selection: []).selected == CleanUpAmount(0))
    }

    @Test func theLastUseIsToldToTheDay() {
        func text(_ activity: CleanUpActivity) -> String { activity.text(now: now, locale: Locale(identifier: "en_GB")) }
        #expect(text(.used(now)) == "Used today")
        #expect(text(.used(now - 3 * day)) == "Used 3 days ago")
        #expect(text(.changed(now - 20 * day)) == "Changed 2 weeks ago")
        #expect(text(.changed(now - 200 * day)) == "Changed 7 months ago")
        // Written by a clock that was ahead.
        #expect(text(.changed(now + 30 * day)) == "Changed today")
    }

    @Test func anItemSaysOnlyWhatItsPlaceHasNotSaid() {
        let used = CleanUpActivity.used(now - 3 * day)
        let project = item("Example", detail: "~/Example", activity: used)
        #expect(project.captions(cost: "Comes back.", showsDetail: false, now: now) == [used.text(now: now)])
        // Two projects of the same name: where they are tells them apart.
        #expect(project.captions(cost: "Comes back.", showsDetail: true, now: now) == ["~/Example", used.text(now: now)])
        let orphan = item("Example", cost: "Nobody needs it.", activity: used)
        #expect(orphan.captions(cost: "Comes back.", showsDetail: false, now: now) == ["Nobody needs it.", used.text(now: now)])
    }

    @Test func whatIsInUseNamesThePrograms() {
        let users = ["Example", "node"]
        let text = "In use by " + users.formatted(.list(type: .and))
        let used = item("Example", cost: "Nobody needs it.", activity: .used(now), users: users)
        // Neither its cost nor its age matters while it cannot go.
        #expect(used.captions(cost: "Comes back.", showsDetail: false, now: now) == [text])
    }

    @Test func aPlaceThatIsPartlyInUseSaysHowMuchOfIt() {
        let free = item("Free"), used = item("Used", size: 30 * megabyte, users: ["node"])
        let both = place("Projects", [used, free])
        #expect(both.partInUse == "\(Format.storage(30 * megabyte)) in use by node")
        #expect(!both.isInUse)
        #expect(place("Projects", [free]).partInUse == nil)
        // In use as a whole: the row says that instead.
        #expect(place("Projects", [used]).partInUse == nil)
        #expect(place("Projects", [used]).isInUse)
        // Each program once.
        #expect(place("Projects", [used, item("More", users: ["zsh", "node"])]).users == ["node", "zsh"])
    }

    @Test func onlyTitlesThatRepeatNeedMore() {
        #expect(place("Projects", [item("One"), item("Two"), item("One")]).ambiguousTitles == ["One"])
    }

    @Test func aScanIsReportedWithItsGaps() {
        func notes(isIncomplete: Bool = false, unreadable: Bool = false, age: TimeInterval = 0) -> [String] {
            CleanUpNotes.about(isIncomplete: isIncomplete, hasUnreadableParts: unreadable, scanned: now - age, now: now)
        }
        #expect(notes().isEmpty)
        #expect(notes(age: 600).isEmpty)
        #expect(notes(isIncomplete: true) == ["The scan was stopped, so there may be more."])
        #expect(notes(unreadable: true) == ["Some folders couldn’t be read: sizes marked ≥ may be larger."])
        let old = notes(isIncomplete: true, age: 3 * day)
        #expect(old.count == 2 && old[1].hasPrefix("Scanned ") && old[1].hasSuffix("Sizes may have changed since."))
    }

    @Test func theButtonNamesTheAmountOrTheReasonItIsDisabled() {
        let ready = CleanUpButtonText(isScanning: false, selectedCount: 2, selected: CleanUpAmount(20 * megabyte))
        #expect(ready.isEnabled && ready.title == "Clean \(Format.storage(20 * megabyte))")
        let empty = CleanUpButtonText(isScanning: false, selectedCount: 0, selected: CleanUpAmount(0))
        #expect(!empty.isEnabled && empty.title == "Nothing selected")
        let early = CleanUpButtonText(isScanning: true, selectedCount: 2, selected: CleanUpAmount(20 * megabyte))
        #expect(!early.isEnabled && early.title == "Scanning…")
    }
}

struct CleanUpQuestionTests {
    private func question(_ chosen: [CleanUpPlace]) -> CleanUpQuestion {
        CleanUpQuestion(chosen, ordinaryCosts: ["Comes back."])
    }

    private let final = "The files are deleted at once, not moved to the Trash."
    private let comesBack = "Programs make them again when they need them"

    @Test func itNamesTheAmountThePlacesAndThatItIsFinal() {
        let question = question([place("Yarn", size: 30 * megabyte), place("npm", size: 10 * megabyte)])
        #expect(question.title == "Remove \(Format.storage(40 * megabyte)) for good?")
        #expect(question.message == "Places: 2. \(final) \(comesBack).")
        #expect(question.warning == nil)
        #expect(question.details == ["Yarn: " + Format.storage(30 * megabyte), "npm: " + Format.storage(10 * megabyte)])
        #expect(question.request {}.isDestructive)
    }

    @Test func whatDoesNotSimplyComeBackIsNamedWithItsCost() {
        let logs = place("Logs", cost: "Gone for good.", isPreselected: false)
        let mixed = question([place("npm"), logs])
        #expect(mixed.message == "Places: 2. \(final) \(comesBack), except for this:")
        #expect(mixed.warning == "Logs: Gone for good.")
        // Nothing among it that would come back, so nothing says so.
        let only = question([logs])
        #expect(only.message == "Places: 1. \(final)")
        #expect(only.warning == "Logs: Gone for good.")
    }

    /// A project somebody worked on yesterday is not ticked by the scan, but comes back like any other.
    @Test func whatWasMerelyUsedLatelyIsNoReasonToWarn() {
        let project = place("Projects", [item("Example", isPreselected: false)])
        #expect(question([project]).warning == nil)
        // Of a place in which everything else is ordinary, only the odd one is named.
        let apps = place("Caches of apps", [item("Example"), item("Update", cost: "Downloaded again.", isPreselected: false)])
        #expect(question([apps]).warning == "Caches of apps: Downloaded again.")
    }

    @Test func aLongQuestionIsCutShort() {
        let models = (1...6).map {
            place("Model \($0)", size: Int64(100 - $0) * megabyte, cost: "Hours \($0).", isPreselected: false)
        }
        let six = question(models)
        #expect(six.details.count == 6)
        #expect(six.warning?.split(separator: "\n") == [
            "• Model 1: Hours 1.", "• Model 2: Hours 2.", "• Model 3: Hours 3.",
            "• More like this: 3. The list says what they cost.",
        ])
        let nine = question(models + [place("npm"), place("pip"), place("Bun")])
        #expect(nine.details.count == 6)
        #expect(nine.details.last == "Others: \(Format.storage((94 + 30) * megabyte))")
    }

    /// The costs the real catalogue takes upon itself, and those it leaves to the user.
    @Test func theCatalogueTellsOrdinaryCostsFromOthers() throws {
        let rules = CleanUpCatalogue.rules()
        let ordinary = CleanUpQuestion.ordinaryCosts
        for id in ["npm", "derived-data", "simulators", "go-build", "ccache", "apps"] {
            #expect(ordinary.contains(try #require(rules.first { $0.id == id }).cost), "\(id)")
        }
        for id in ["logs", "playwright", "huggingface", "yarn-berry", "other-caches", "device-support"] {
            #expect(!ordinary.contains(try #require(rules.first { $0.id == id }).cost), "\(id)")
        }
    }

    @Test func theQuestionIsAboutWhatIsChosenAndNothingElse() async throws {
        let made = try CleanUpTestHome()
        try made.file(".npm/_cacache/content", bytes: 40_000)
        try made.file("Library/Caches/pip/http", bytes: 90_000)
        try made.file("Library/Caches/Example/a", bytes: 8_000)
        try made.file("Library/Caches/Sample/b", bytes: 20_000)
        let model = made.model()
        model.scan()
        try await made.waitUntil("the scan") { !model.isBusy }
        #expect(model.chosenPlaces.map(\.id) == ["pip", "npm"])
        let other = try #require(model.sections.flatMap(\.places).first { $0.id == "other-caches" })
        model.setSelected(true, try #require(other.items.first { $0.title == "Example" }))
        #expect(model.chosenPlaces.map(\.id) == ["pip", "npm", "other-caches"])
        #expect(model.chosenPlaces.last?.items.map(\.title) == ["Example"])
        #expect(model.chosenPlaces.reduce(0) { $0 + $1.size } == model.selectedBytes)
    }
}

struct CleanUpOutcomeTests {
    private let gigabyte: Int64 = 1_000_000_000

    @Test func whatWasRemovedIsToldApartFromWhatTheDiskGained() {
        let outcome = CleanUpOutcome(CleanUpResult(removedBytes: 3 * gigabyte, removedItems: 4,
                                                   freeBefore: 40 * gigabyte, freeAfter: 43 * gigabyte))
        #expect(outcome.title == "\(Format.storage(3 * gigabyte)) removed")
        #expect(outcome.title.contains(outcome.amount ?? "—"))
        #expect(outcome.details == [
            "The disk has \(Format.storage(3 * gigabyte)) more free space now: \(Format.storage(43 * gigabyte)).",
        ])
        #expect(outcome.skippedTitle == nil)
        #expect(outcome.announcement == outcome.title + "\n" + outcome.details[0])
    }

    @Test func aDiskThatGainedLessIsExplained() {
        let result = CleanUpResult(removedBytes: 3 * gigabyte, removedItems: 4, freeBefore: 40 * gigabyte,
                                   freeAfter: 40 * gigabyte, snapshots: 2)
        let outcome = CleanUpOutcome(result)
        #expect(outcome.details.first == "The disk has no more free space than before: \(Format.storage(40 * gigabyte)).")
        #expect(outcome.details.count == 2 && outcome.details.last == result.explanation)
    }

    /// Too little to be missed among all that is written to a disk, but the page says why there is no more space all the same.
    @Test func aSmallRemovalThatGainedNothingHasItsReasonToo() {
        let result = CleanUpResult(removedBytes: 90 * megabyte, removedItems: 1, freeBefore: 40 * gigabyte,
                                   freeAfter: 40 * gigabyte - 30 * megabyte, snapshots: 0)
        let free = Format.storage(40 * gigabyte - 30 * megabyte)
        #expect(result.explanation == nil)
        #expect(CleanUpOutcome(result).details == [
            "The disk has no more free space than before: \(free). Other programs write to it as well.",
        ])
    }

    @Test func withoutAReadingOfTheDiskNothingIsClaimed() {
        #expect(CleanUpOutcome(CleanUpResult(removedBytes: gigabyte, removedItems: 1)).details.isEmpty)
    }

    @Test func whatWasLeftIsListedWithTheReason() {
        func skipped(_ title: String, _ reason: CleanUpResult.Skipped.Reason) -> CleanUpResult.Skipped {
            CleanUpResult.Skipped(id: item(title).id, title: title, reason: reason)
        }
        let outcome = CleanUpOutcome(CleanUpResult(skipped: [
            skipped("npm", .inUse(["node"])), skipped("pip", .changed), skipped("Bun", .filesLeft(3)), skipped("uv", .refused),
        ], wasStopped: true, freeBefore: gigabyte, freeAfter: gigabyte))
        #expect(!outcome.hasRemoved && outcome.title == "Nothing was removed")
        // The free space has nothing to do with it.
        #expect(outcome.details == ["You stopped it. What is left is still selected."])
        #expect(outcome.skipped.map(\.reason) == [
            "In use by node", "It has changed since the scan.",
            "Files left behind: 3. They are in use, locked or belong to somebody else.", "macOS didn’t allow it.",
        ])
        #expect(outcome.skippedTitle == "Not removed (4)")
        #expect(outcome.announcement.hasSuffix("Not removed (4)"))
    }
}

struct CheckStateTests {
    @Test func aClickOnSomeChoosesAll() {
        #expect(CheckState.off.isOnAfterClick)
        #expect(CheckState.mixed.isOnAfterClick)
        #expect(!CheckState.on.isOnAfterClick)
    }
}
